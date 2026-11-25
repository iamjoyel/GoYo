"""Blocks made offline, synced when the phone is online.

A Nearby block is enforced on the phone the moment it is made; this is what
happens when that phone next reaches the server:

* **Blocking a key must never say whose key it is.** Nobody can link a key to
  an account, so a block on a stranger's key stays out of Connect: a Connect
  block shows up in the blocker's block list with a name and a photo, and even
  a silent one would make the person vanish from the blocker's search. A
  matched pair already know each other, so for them the block does reach
  Connect.
* the upload is idempotent -- a queue that resends after a dropped response
  creates nothing twice, signals included;
* the phone downloads the keys it blocked plus HASHES of every other active
  key of every account it blocked, so a new phone is refused -- but the hashes
  cannot be used to find or follow anyone;
* signals ride only with a block stored by that call, from a fixed vocabulary,
  as counts.
"""
from test_support_nearby import keyring, use_scratch_db

_DB = use_scratch_db(__file__)

import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from test_support_nearby import (drop_scratch_db, ensure_ca,  # noqa: E402
                                 headers, match, register, user)

client = TestClient(main.app)
keys = keyring(__name__)


def setup_module(module):
    ensure_ca()


def teardown_module(module):
    drop_scratch_db(_DB)


def _rows(model, **eq):
    db = main.SessionLocal()
    try:
        q = db.query(model)
        for k, v in eq.items():
            q = q.filter(getattr(model, k) == v)
        return q.all()
    finally:
        db.close()


def _block(email, *key_hexes, signals=None):
    body = {"blocks": [{"key": k} for k in key_hexes]}
    if signals is not None:
        body["signals"] = signals
    return client.post("/api/nearby/blocks", json=body, headers=headers(email))


def _download(email):
    r = client.get("/api/nearby/blocks", headers=headers(email))
    assert r.status_code == 200, r.text
    assert "@" not in r.text
    return r.json()


def test_blocking_a_strangers_key_never_reveals_whose_it_is():
    """The attack: hear a key over Bluetooth, block it, then read Connect."""
    user("blk_spy@goyo.test")
    user("blk_stranger@goyo.test", "Stranger Danger")
    register(client, "blk_stranger@goyo.test", keys(79))
    assert _block("blk_spy@goyo.test", keys(79).ed_hex).status_code == 200
    # Recorded for the server (moderation, other phones)...
    [row] = _rows(main.NearbyBlock, blocker_email="blk_spy@goyo.test")
    assert row.blocked_email == "blk_stranger@goyo.test"
    # ...but nothing on Connect, and nothing the blocker can read back.
    assert _rows(main.ConnectBlock, blocker_email="blk_spy@goyo.test") == []
    listed = client.get("/api/connect/blocks/blk_spy@goyo.test",
                        headers=headers("blk_spy@goyo.test"))
    assert "Stranger" not in listed.text


def test_blocking_a_matchs_key_also_blocks_them_on_connect():
    user("blk_me@goyo.test")
    user("blk_them@goyo.test")
    register(client, "blk_them@goyo.test", keys(80))
    match("blk_me@goyo.test", "blk_them@goyo.test")
    assert _block("blk_me@goyo.test", keys(80).ed_hex).status_code == 200
    assert len(_rows(main.ConnectBlock, blocker_email="blk_me@goyo.test",
                     blocked_email="blk_them@goyo.test")) == 1


def test_a_replayed_upload_changes_nothing_signals_included():
    user("blk_replay@goyo.test")
    user("blk_replay_them@goyo.test")
    register(client, "blk_replay_them@goyo.test", keys(81))
    match("blk_replay@goyo.test", "blk_replay_them@goyo.test")
    sig = [{"key": keys(81).ed_hex, "kind": "rate_limited", "count": 3}]
    for _ in range(3):
        assert _block("blk_replay@goyo.test", keys(81).ed_hex,
                      signals=sig).status_code == 200
    assert len(_rows(main.NearbyBlock, blocker_email="blk_replay@goyo.test")) == 1
    assert len(_rows(main.ConnectBlock,
                     blocker_email="blk_replay@goyo.test")) == 1
    assert len(_rows(main.RiskSignal, subject_key=keys(81).ed_hex)) == 1


def test_signals_without_a_new_block_are_dropped():
    user("blk_nosig@goyo.test")
    _block("blk_nosig@goyo.test", "ab" * 32)
    for _ in range(5):
        _block("blk_nosig@goyo.test", signals=[
            {"key": "ab" * 32, "kind": "rate_limited", "count": 1000}])
    assert _rows(main.RiskSignal, subject_key="ab" * 32) == []


def test_an_unknown_key_is_still_blocked_without_an_account():
    user("blk_unknown@goyo.test")
    r = _block("blk_unknown@goyo.test", "cd" * 32)
    assert r.status_code == 200
    rows = _rows(main.NearbyBlock, blocker_email="blk_unknown@goyo.test")
    assert rows[0].blocked_email is None
    # Registered later: a resend fills in the account.
    user("blk_late@goyo.test")
    k = keys(90)
    assert _block("blk_unknown@goyo.test", k.ed_hex).status_code == 200
    register(client, "blk_late@goyo.test", k)
    _block("blk_unknown@goyo.test", k.ed_hex)
    row = [r for r in _rows(main.NearbyBlock, blocker_email="blk_unknown@goyo.test")
           if r.blocked_key == k.ed_hex][0]
    assert row.blocked_email == "blk_late@goyo.test"


def test_blocking_your_own_key_is_ignored():
    user("blk_self@goyo.test")
    register(client, "blk_self@goyo.test", keys(82))
    assert _block("blk_self@goyo.test", keys(82).ed_hex).status_code == 200
    assert _rows(main.NearbyBlock, blocker_email="blk_self@goyo.test") == []


def test_the_download_refuses_their_new_phone_by_hash_only():
    user("blk_dl@goyo.test")
    user("blk_dl_them@goyo.test")
    register(client, "blk_dl_them@goyo.test", keys(83))
    _block("blk_dl@goyo.test", keys(83).ed_hex)
    register(client, "blk_dl_them@goyo.test", keys(84))   # a new phone
    got = _download("blk_dl@goyo.test")
    assert got["keys"] == [keys(83).ed_hex]
    assert main.block_hash(keys(84).ed_hex) in got["key_hashes"]
    # The new key itself is never handed out.
    assert keys(84).ed_hex not in str(got)


def test_revoked_keys_are_not_in_the_hashes():
    user("blk_rv@goyo.test")
    user("blk_rv_them@goyo.test")
    register(client, "blk_rv_them@goyo.test", keys(91))
    _block("blk_rv@goyo.test", keys(91).ed_hex)
    kid = register(client, "blk_rv_them@goyo.test", keys(92)).json()["key_id"]
    client.delete(f"/api/nearby/device-keys/{kid}",
                  headers=headers("blk_rv_them@goyo.test"))
    got = _download("blk_rv@goyo.test")
    assert main.block_hash(keys(92).ed_hex) not in got["key_hashes"]


def test_a_connect_block_on_a_stranger_reveals_nothing_about_their_keys():
    """The security review's attack: block a Discover card, fetch the list,
    test the hash of a key heard over Bluetooth, unblock. A hit would say
    whose key it is. An unmatched Connect block therefore adds nothing."""
    user("blk_c@goyo.test")
    user("blk_c_them@goyo.test")
    register(client, "blk_c_them@goyo.test", keys(85))
    db = main.SessionLocal()
    try:
        db.add(main.ConnectBlock(blocker_email="blk_c@goyo.test",
                                 blocked_email="blk_c_them@goyo.test",
                                 created_at=main._now_str()))
        db.commit()
    finally:
        db.close()
    got = _download("blk_c@goyo.test")
    assert main.block_hash(keys(85).ed_hex) not in got["key_hashes"]
    assert got["keys"] == []


def test_a_connect_block_on_a_match_reaches_nearby_as_hashes_not_keys():
    user("blk_cm@goyo.test")
    user("blk_cm_them@goyo.test")
    register(client, "blk_cm_them@goyo.test", keys(95))
    match("blk_cm@goyo.test", "blk_cm_them@goyo.test")
    db = main.SessionLocal()
    try:
        db.add(main.ConnectBlock(blocker_email="blk_cm@goyo.test",
                                 blocked_email="blk_cm_them@goyo.test",
                                 created_at=main._now_str()))
        db.commit()
    finally:
        db.close()
    got = _download("blk_cm@goyo.test")
    assert got["keys"] == []
    assert got["key_hashes"] == [main.block_hash(keys(95).ed_hex)]


def test_being_blocked_hands_you_nothing_of_the_blockers():
    user("blk_victim@goyo.test")
    user("blk_pest@goyo.test")
    register(client, "blk_victim@goyo.test", keys(86))
    register(client, "blk_pest@goyo.test", keys(87))
    _block("blk_victim@goyo.test", keys(87).ed_hex)
    got = _download("blk_pest@goyo.test")
    assert got == {"keys": [], "key_hashes": [], "truncated": False}


def test_unblocking_removes_only_your_own_block():
    user("blk_undo@goyo.test")
    user("blk_undo_other@goyo.test")
    user("blk_undo_them@goyo.test")
    register(client, "blk_undo_them@goyo.test", keys(88))
    match("blk_undo@goyo.test", "blk_undo_them@goyo.test")
    _block("blk_undo@goyo.test", keys(88).ed_hex)
    _block("blk_undo_other@goyo.test", keys(88).ed_hex)
    r = client.delete(f"/api/nearby/blocks/{keys(88).ed_hex}",
                      headers=headers("blk_undo@goyo.test"))
    assert r.status_code == 200
    assert _rows(main.NearbyBlock, blocker_email="blk_undo@goyo.test") == []
    assert len(_rows(main.NearbyBlock,
                     blocker_email="blk_undo_other@goyo.test")) == 1
    # Connect has its own unblock, in Account settings.
    assert len(_rows(main.ConnectBlock,
                     blocker_email="blk_undo@goyo.test")) == 1


def test_signals_ride_only_with_a_block_and_only_known_kinds():
    user("blk_sig@goyo.test")
    user("blk_sig_them@goyo.test")
    register(client, "blk_sig_them@goyo.test", keys(89))
    other = "ef" * 32
    r = _block("blk_sig@goyo.test", keys(89).ed_hex, signals=[
        {"key": keys(89).ed_hex, "kind": "duplicate_messages", "count": 4},
        {"key": keys(89).ed_hex, "kind": "made_up", "count": 1},
        {"key": keys(89).ed_hex, "kind": "rate_limited", "count": 10 ** 9},
        {"key": other, "kind": "link_warning", "count": 1},   # not blocked
    ])
    assert r.status_code == 200
    rows = _rows(main.RiskSignal, subject_key=keys(89).ed_hex)
    assert sorted((s.kind, s.count) for s in rows) == [
        ("duplicate_messages", 4), ("rate_limited", 1000)]
    assert all(s.subject_email == "blk_sig_them@goyo.test" and
               s.source == "block" for s in rows)
    assert _rows(main.RiskSignal, subject_key=other) == []


def test_a_malformed_key_is_skipped_not_fatal_to_the_batch():
    user("blk_bad@goyo.test")
    r = _block("blk_bad@goyo.test", "XYZ", "12" * 32)
    assert r.status_code == 200 and r.json()["stored"] == 1
    assert [b.blocked_key for b in
            _rows(main.NearbyBlock, blocker_email="blk_bad@goyo.test")] == [
        "12" * 32]
    assert _block("blk_bad@goyo.test",
                  *[f"{i:064x}" for i in range(51)]).status_code == 422
    assert client.post("/api/nearby/blocks",
                       json={"blocks": []}).status_code == 401



def test_your_block_is_kept_even_when_they_had_blocked_you_first():
    user("blk_first_a@goyo.test")
    user("blk_first_b@goyo.test")
    register(client, "blk_first_b@goyo.test", keys(93))
    match("blk_first_a@goyo.test", "blk_first_b@goyo.test")
    db = main.SessionLocal()
    try:
        db.add(main.ConnectBlock(blocker_email="blk_first_b@goyo.test",
                                 blocked_email="blk_first_a@goyo.test",
                                 created_at=main._now_str()))
        db.commit()
    finally:
        db.close()
    _block("blk_first_a@goyo.test", keys(93).ed_hex)
    # When B lifts their block, A's own block must still be there.
    assert len(_rows(main.ConnectBlock, blocker_email="blk_first_a@goyo.test",
                     blocked_email="blk_first_b@goyo.test")) == 1


def test_deleting_an_account_keeps_other_peoples_blocks_on_its_keys():
    """Deleted from the web, the account can leave its keys on a phone."""
    user("blk_keep@goyo.test")
    user("blk_keep_gone@goyo.test")
    register(client, "blk_keep_gone@goyo.test", keys(94))
    _block("blk_keep@goyo.test", keys(94).ed_hex)
    db = main.SessionLocal()
    try:
        main.purge_personal_data(db, "blk_keep_gone@goyo.test", main._account_id(db, "blk_keep_gone@goyo.test"))
        db.commit()
    finally:
        db.close()
    [row] = _rows(main.NearbyBlock, blocker_email="blk_keep@goyo.test")
    assert row.blocked_key == keys(94).ed_hex
    assert row.blocked_email is None
    assert keys(94).ed_hex in _download("blk_keep@goyo.test")["keys"]
