""""Add on Connect": two people who met offline become a Connect match.

Both tapped it on their own phones, and both phones signed the same
statement. Whichever phone reaches the internet first uploads it. What must
hold:

* both signatures, over keys registered to two different accounts, and the
  uploader is one of the two -- nobody can link two other people;
* it expires (72 h at most) and is single use per consent id;
* a block either way, a restriction or a shadowban means "not linked", and
  all three look the same, so the answer tells nobody why;
* the match is created exactly as a mutual like creates one (the same helper),
  so the bell, the push and the live socket all behave the same;
* the answer names the other person by public id only.
"""
import base64
import time

from test_support_nearby import keyring, use_scratch_db

_DB = use_scratch_db(__file__)

import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from nearby_ca import tlv, u8, u64  # noqa: E402
from test_support_nearby import (add_action, b64, drop_scratch_db,  # noqa: E402
                                 ensure_ca, headers, register, user)

client = TestClient(main.app)
keys = keyring(__name__)


def setup_module(module):
    ensure_ca()


def teardown_module(module):
    drop_scratch_db(_DB)


def _consent(ka, kb, *, consent_id=None, created=None, ttl=72 * 3600,
             sign_lo=None, sign_hi=None):
    lo, hi = sorted([ka, kb], key=lambda k: k.ed_pub)
    now = int(time.time()) if created is None else created
    stmt = tlv([(0x00, b"GoYoLink/2"), (0x01, u8(1)),
                (0x02, consent_id or bytes(range(16))), (0x03, lo.ed_pub),
                (0x04, hi.ed_pub), (0x05, b"\x02" * 16), (0x06, u64(now)),
                (0x07, u64(now + ttl))])
    return {"statement": b64(stmt),
            "sig_lo": b64((sign_lo or lo).ed_priv.sign(stmt)),
            "sig_hi": b64((sign_hi or hi).ed_priv.sign(stmt))}


def _pair(a, b, sa, sb, b_opts=None):
    user(a)
    user(b, **(b_opts or {}))
    assert register(client, a, keys(sa)).status_code in (200, 403)
    assert register(client, b, keys(sb)).status_code in (200, 403)
    return keys(sa), keys(sb)


def _post(email, body):
    return client.post("/api/nearby/link-consents", json=body,
                       headers=headers(email))


def _matches(a, b):
    db = main.SessionLocal()
    try:
        lo, hi = sorted([a, b])
        return db.query(main.ConnectMatch).filter(
            main.ConnectMatch.user_a == lo,
            main.ConnectMatch.user_b == hi).all()
    finally:
        db.close()


def _cid(n):
    return bytes([n]) * 16


def test_two_signatures_make_a_match_like_a_mutual_like_does():
    ka, kb = _pair("lk_a@goyo.test", "lk_b@goyo.test", 130, 131)
    r = _post("lk_a@goyo.test", _consent(ka, kb, consent_id=_cid(1)))
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["status"] == "linked"
    [m] = _matches("lk_a@goyo.test", "lk_b@goyo.test")
    assert body["match_id"] == m.id
    assert "@" not in r.text
    db = main.SessionLocal()
    try:
        bells = db.query(main.ConnectNotification).filter(
            main.ConnectNotification.type == "match",
            main.ConnectNotification.user_email.in_(
                ["lk_a@goyo.test", "lk_b@goyo.test"])).all()
        assert sorted(n.user_email for n in bells) == [
            "lk_a@goyo.test", "lk_b@goyo.test"]
    finally:
        db.close()


def test_either_phone_may_upload_and_a_replay_answers_the_same():
    ka, kb = _pair("lk_c@goyo.test", "lk_d@goyo.test", 132, 133)
    body = _consent(ka, kb, consent_id=_cid(2))
    first = _post("lk_c@goyo.test", body)
    second = _post("lk_d@goyo.test", body)
    assert first.json()["status"] == second.json()["status"] == "linked"
    assert first.json()["match_id"] == second.json()["match_id"]
    # Each side is told about the OTHER person.
    assert first.json()["public_id"] != second.json()["public_id"]
    assert len(_matches("lk_c@goyo.test", "lk_d@goyo.test")) == 1


def test_a_third_person_cannot_link_two_others():
    ka, kb = _pair("lk_e@goyo.test", "lk_f@goyo.test", 134, 135)
    user("lk_meddler@goyo.test")
    register(client, "lk_meddler@goyo.test", keys(136))
    r = _post("lk_meddler@goyo.test", _consent(ka, kb, consent_id=_cid(3)))
    assert r.status_code == 403
    assert _matches("lk_e@goyo.test", "lk_f@goyo.test") == []


def test_one_person_signing_twice_is_not_consent():
    ka, kb = _pair("lk_g@goyo.test", "lk_h@goyo.test", 137, 138)
    lo = min(ka, kb, key=lambda k: k.ed_pub)
    r = _post("lk_g@goyo.test", _consent(ka, kb, consent_id=_cid(4),
                                         sign_lo=lo, sign_hi=lo))
    assert r.status_code == 422
    assert _matches("lk_g@goyo.test", "lk_h@goyo.test") == []


def test_an_expired_or_overlong_consent_is_refused():
    ka, kb = _pair("lk_i@goyo.test", "lk_j@goyo.test", 139, 140)
    old = _post("lk_i@goyo.test", _consent(ka, kb, consent_id=_cid(5),
                                           created=int(time.time()) - 80 * 3600))
    assert old.status_code == 400
    long = _post("lk_i@goyo.test", _consent(ka, kb, consent_id=_cid(6),
                                            ttl=30 * 86400))
    assert long.status_code == 400


def test_the_same_consent_id_with_other_contents_is_refused():
    ka, kb = _pair("lk_k@goyo.test", "lk_l@goyo.test", 141, 142)
    assert _post("lk_k@goyo.test",
                 _consent(ka, kb, consent_id=_cid(7))).status_code == 200
    other = _consent(ka, kb, consent_id=_cid(7), created=int(time.time()) - 5)
    assert _post("lk_k@goyo.test", other).status_code == 409


def test_a_block_a_restriction_and_a_shadowban_all_look_the_same():
    answers = []
    # A block.
    ka, kb = _pair("lk_blk_a@goyo.test", "lk_blk_b@goyo.test", 143, 144)
    db = main.SessionLocal()
    try:
        db.add(main.ConnectBlock(blocker_email="lk_blk_b@goyo.test",
                                 blocked_email="lk_blk_a@goyo.test",
                                 created_at=main._now_str()))
        db.commit()
    finally:
        db.close()
    answers.append(_post("lk_blk_a@goyo.test",
                         _consent(ka, kb, consent_id=_cid(8))))
    # A restriction (registered first, restricted after).
    ka, kb = _pair("lk_rst_a@goyo.test", "lk_rst_b@goyo.test", 145, 146)
    add_action("lk_rst_b@goyo.test", "connect_restricted")
    answers.append(_post("lk_rst_a@goyo.test",
                         _consent(ka, kb, consent_id=_cid(9))))
    # A shadowban.
    ka, kb = _pair("lk_sb_a@goyo.test", "lk_sb_b@goyo.test", 147, 148,
                   b_opts={"shadowbanned": True})
    answers.append(_post("lk_sb_a@goyo.test",
                         _consent(ka, kb, consent_id=_cid(10))))
    assert [a.status_code for a in answers] == [200, 200, 200]
    assert [a.json() for a in answers] == [{"status": "not_linked"}] * 3
    for a, b in (("lk_blk_a", "lk_blk_b"), ("lk_rst_a", "lk_rst_b"),
                 ("lk_sb_a", "lk_sb_b")):
        assert _matches(f"{a}@goyo.test", f"{b}@goyo.test") == []


def test_a_key_nobody_registered_yet_is_pending_not_refused():
    user("lk_m@goyo.test")
    register(client, "lk_m@goyo.test", keys(149))
    offline_forever = keys(150)
    # Built once: the phone resends the same signed bytes, never new ones.
    consent = _consent(keys(149), offline_forever, consent_id=_cid(11))
    r = _post("lk_m@goyo.test", consent)
    assert r.status_code == 200
    assert r.json()["status"] == "pending"
    # Once they register, a resend links them.
    user("lk_n@goyo.test")
    register(client, "lk_n@goyo.test", offline_forever)
    again = _post("lk_m@goyo.test", consent)
    assert again.json()["status"] == "linked"


def test_two_keys_of_one_account_are_not_a_link():
    user("lk_solo@goyo.test")
    register(client, "lk_solo@goyo.test", keys(151))
    register(client, "lk_solo@goyo.test", keys(152))
    r = _post("lk_solo@goyo.test",
              _consent(keys(151), keys(152), consent_id=_cid(12)))
    assert r.json() == {"status": "not_linked"}


def test_malformed_uploads_are_refused():
    user("lk_bad@goyo.test")
    assert _post("lk_bad@goyo.test", {"statement": "%%%", "sig_lo": "",
                                      "sig_hi": ""}).status_code == 422
    junk = base64.b64encode(b"\x00\x00\x01a").decode()
    assert _post("lk_bad@goyo.test", {"statement": junk,
                                      "sig_lo": b64(b"\x00" * 64),
                                      "sig_hi": b64(b"\x00" * 64)}).status_code == 422
    assert client.post("/api/nearby/link-consents", json={}).status_code in (401, 422)


def test_a_nearby_block_either_way_means_not_linked():
    ka, kb = _pair("lk_nb_a@goyo.test", "lk_nb_b@goyo.test", 153, 154)
    client.post("/api/nearby/blocks", json={"blocks": [{"key": ka.ed_hex}]},
                headers=headers("lk_nb_b@goyo.test"))
    r = _post("lk_nb_a@goyo.test", _consent(ka, kb, consent_id=_cid(13)))
    assert r.json() == {"status": "not_linked"}



def test_a_retired_key_cannot_speak_for_its_owner():
    """A stolen phone whose key the owner retired: its holder must not be able
    to link the owner to a stranger (and so learn their handle)."""
    ka, kb = _pair("lk_thief@goyo.test", "lk_victim@goyo.test", 155, 156)
    kid = register(client, "lk_victim@goyo.test", kb).json()["key_id"]
    client.delete(f"/api/nearby/device-keys/{kid}",
                  headers=headers("lk_victim@goyo.test"))
    r = _post("lk_thief@goyo.test", _consent(ka, kb, consent_id=_cid(14)))
    assert r.json()["status"] != "linked"
    assert "public_id" not in r.json()
    assert _matches("lk_thief@goyo.test", "lk_victim@goyo.test") == []


def test_a_consent_made_in_the_future_is_refused():
    ka, kb = _pair("lk_fut_a@goyo.test", "lk_fut_b@goyo.test", 157, 158)
    future = int(time.time()) + 5 * 365 * 86400
    r = _post("lk_fut_a@goyo.test", _consent(ka, kb, consent_id=_cid(15),
                                             created=future))
    assert r.status_code == 400


def test_a_suspended_or_deleted_account_is_never_linked():
    ka, kb = _pair("lk_st_a@goyo.test", "lk_st_b@goyo.test", 159, 160)
    db = main.SessionLocal()
    try:
        u = db.query(main.User).filter(
            main.User.email == "lk_st_b@goyo.test").first()
        u.status = "Deleted"
        db.commit()
    finally:
        db.close()
    r = _post("lk_st_a@goyo.test", _consent(ka, kb, consent_id=_cid(16)))
    assert r.json() == {"status": "not_linked"}


def test_a_resend_after_the_match_is_gone_answers_not_linked():
    ka, kb = _pair("lk_gone_a@goyo.test", "lk_gone_b@goyo.test", 161, 162)
    body = _consent(ka, kb, consent_id=_cid(17))
    assert _post("lk_gone_a@goyo.test", body).json()["status"] == "linked"
    db = main.SessionLocal()
    try:
        for m in db.query(main.ConnectMatch).filter(
                main.ConnectMatch.user_a.in_(["lk_gone_a@goyo.test",
                                              "lk_gone_b@goyo.test"])):
            db.delete(m)
        db.commit()
    finally:
        db.close()
    r = _post("lk_gone_a@goyo.test", body)
    assert r.status_code == 200
    assert r.json() == {"status": "not_linked"}


def test_a_swipe_match_in_another_case_is_reused_not_duplicated():
    ka, kb = _pair("lk_cs_a@goyo.test", "lk_cs_b@goyo.test", 163, 164)
    db = main.SessionLocal()
    try:
        db.add(main.ConnectMatch(user_a="LK_CS_A@goyo.test",
                                 user_b="lk_cs_b@goyo.test",
                                 created_at=main._now_str()))
        db.commit()
    finally:
        db.close()
    r = _post("lk_cs_a@goyo.test", _consent(ka, kb, consent_id=_cid(18)))
    assert r.json()["status"] == "linked"
    db = main.SessionLocal()
    try:
        n = db.query(main.ConnectMatch).filter(
            main.func.lower(main.ConnectMatch.user_a).in_(
                ["lk_cs_a@goyo.test", "lk_cs_b@goyo.test"])).count()
        assert n == 1
    finally:
        db.close()
