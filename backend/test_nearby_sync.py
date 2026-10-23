"""Who may recognise whom offline: preferences and the keys of Connect matches.

Two matched travellers recognise each other over Bluetooth because each phone
downloaded the other's Nearby keys here while online. That is a real
disclosure -- a match can tell when you are nearby -- so the list is narrow:

* only matches, and only while neither has blocked the other;
* not someone who turned "matches can find me nearby" off, or excluded this
  one match, and nothing at all for a caller who turned it off themselves
  (recognition needs both phones, so their list would be useless anyway);
* not a shadowbanned or Nearby-restricted account;
* active keys only, and never an email address.
"""
from test_support_nearby import keyring, use_scratch_db

_DB = use_scratch_db(__file__)

import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from test_support_nearby import (add_action, drop_scratch_db,  # noqa: E402
                                 ensure_ca, headers, match, register,
                                 user)

client = TestClient(main.app)
keys = keyring(__name__)


def setup_module(module):
    ensure_ca()


def teardown_module(module):
    drop_scratch_db(_DB)


def _match_keys(email):
    r = client.get("/api/nearby/match-keys", headers=headers(email))
    assert r.status_code == 200, r.text
    assert "@" not in r.text
    return {m["match_id"]: m for m in r.json()["matches"]}


def _pair(a, b, seed_a, seed_b):
    user(a)
    user(b)
    assert register(client, a, keys(seed_a)).status_code == 200
    assert register(client, b, keys(seed_b)).status_code == 200
    return match(a, b)


def test_a_match_gets_the_others_active_keys():
    mid = _pair("mk_a@goyo.test", "mk_b@goyo.test", 60, 61)
    got = _match_keys("mk_a@goyo.test")
    assert got[mid]["keys"] == [{"ed_pub": keys(61).ed_hex,
                                 "x_pub": keys(61).x_hex}]
    assert got[mid]["public_id"]
    assert _match_keys("mk_b@goyo.test")[mid]["keys"][0]["ed_pub"] == \
        keys(60).ed_hex


def test_someone_you_have_not_matched_is_not_listed():
    user("mk_stranger@goyo.test")
    register(client, "mk_stranger@goyo.test", keys(62))
    assert all(keys(62).ed_hex not in str(m)
               for m in _match_keys("mk_a@goyo.test").values())


def test_a_block_either_way_hides_the_keys():
    mid = _pair("mk_blk_a@goyo.test", "mk_blk_b@goyo.test", 63, 64)
    db = main.SessionLocal()
    try:
        db.add(main.ConnectBlock(blocker_email="mk_blk_b@goyo.test",
                                 blocked_email="mk_blk_a@goyo.test",
                                 created_at=main._now_str()))
        db.commit()
    finally:
        db.close()
    assert mid not in _match_keys("mk_blk_a@goyo.test")
    assert mid not in _match_keys("mk_blk_b@goyo.test")


def test_turning_sharing_off_hides_you_and_hides_them_from_you():
    mid = _pair("mk_off_a@goyo.test", "mk_off_b@goyo.test", 65, 66)
    r = client.put("/api/nearby/preferences",
                   json={"share_with_matches": False, "excluded_match_ids": []},
                   headers=headers("mk_off_b@goyo.test"))
    assert r.status_code == 200
    assert mid not in _match_keys("mk_off_a@goyo.test")
    assert _match_keys("mk_off_b@goyo.test") == {}


def test_excluding_one_match_hides_only_that_one():
    mid1 = _pair("mk_ex@goyo.test", "mk_ex_1@goyo.test", 67, 68)
    user("mk_ex_2@goyo.test")
    register(client, "mk_ex_2@goyo.test", keys(69))
    mid2 = match("mk_ex@goyo.test", "mk_ex_2@goyo.test")
    r = client.put("/api/nearby/preferences",
                   json={"share_with_matches": True,
                         "excluded_match_ids": [mid1]},
                   headers=headers("mk_ex@goyo.test"))
    assert r.status_code == 200
    assert client.get("/api/nearby/preferences",
                      headers=headers("mk_ex@goyo.test")).json() == {
        "share_with_matches": True, "excluded_match_ids": [mid1]}
    # The excluded match no longer gets mk_ex's keys...
    assert mid1 not in _match_keys("mk_ex_1@goyo.test")
    assert mid2 in _match_keys("mk_ex_2@goyo.test")
    # ...and mk_ex no longer gets theirs either.
    mine = _match_keys("mk_ex@goyo.test")
    assert mid1 not in mine and mid2 in mine


def test_you_can_only_exclude_your_own_matches():
    user("mk_other@goyo.test")
    mid = _pair("mk_own_a@goyo.test", "mk_own_b@goyo.test", 70, 71)
    r = client.put("/api/nearby/preferences",
                   json={"share_with_matches": True, "excluded_match_ids": [mid]},
                   headers=headers("mk_other@goyo.test"))
    assert r.status_code == 422


def test_revoked_keys_are_left_out():
    mid = _pair("mk_rev_a@goyo.test", "mk_rev_b@goyo.test", 72, 73)
    key_id = register(client, "mk_rev_b@goyo.test", keys(73)).json()["key_id"]
    client.delete(f"/api/nearby/device-keys/{key_id}",
                  headers=headers("mk_rev_b@goyo.test"))
    assert mid not in _match_keys("mk_rev_a@goyo.test")


def test_shadowbanned_and_restricted_accounts_are_left_out():
    user("mk_sb@goyo.test", shadowbanned=True)
    user("mk_sb_peer@goyo.test")
    # Registration needs a certificate, which a shadowban does not stop.
    register(client, "mk_sb@goyo.test", keys(74))
    register(client, "mk_sb_peer@goyo.test", keys(75))
    mid_sb = match("mk_sb@goyo.test", "mk_sb_peer@goyo.test")
    assert mid_sb not in _match_keys("mk_sb_peer@goyo.test")

    mid_r = _pair("mk_r@goyo.test", "mk_r_peer@goyo.test", 76, 77)
    add_action("mk_r@goyo.test", "nearby_restricted")
    assert mid_r not in _match_keys("mk_r_peer@goyo.test")
    assert _match_keys("mk_r@goyo.test") == {}


def test_preferences_need_a_token():
    assert client.get("/api/nearby/preferences").status_code == 401
    assert client.get("/api/nearby/match-keys").status_code == 401


def test_a_suspended_match_and_a_suspended_caller_get_nothing():
    mid = _pair("mk_sus_a@goyo.test", "mk_sus_b@goyo.test", 78, 79)
    add_action("mk_sus_b@goyo.test", "suspended")
    assert mid not in _match_keys("mk_sus_a@goyo.test")
    db = main.SessionLocal()
    try:
        u = db.query(main.User).filter(
            main.User.email == "mk_sus_a@goyo.test").first()
        u.status = "Suspended"      # suspended by the Users page, no action row
        db.commit()
    finally:
        db.close()
    # The caller's own token was not bumped here, so they can still ask.
    assert _match_keys("mk_sus_a@goyo.test") == {}


def test_a_match_row_written_in_another_case_still_counts():
    user("mk_case_a@goyo.test")
    user("mk_case_b@goyo.test")
    register(client, "mk_case_a@goyo.test", keys(96))
    register(client, "mk_case_b@goyo.test", keys(97))
    db = main.SessionLocal()
    try:
        m = main.ConnectMatch(user_a="MK_Case_A@goyo.test",
                              user_b="mk_case_b@goyo.test",
                              created_at=main._now_str())
        db.add(m)
        db.commit()
        mid = m.id
    finally:
        db.close()
    assert mid in _match_keys("mk_case_b@goyo.test")
    # And a block in another case still hides them.
    db = main.SessionLocal()
    try:
        db.add(main.ConnectBlock(blocker_email="MK_CASE_A@goyo.test",
                                 blocked_email="mk_case_b@goyo.test",
                                 created_at=main._now_str()))
        db.commit()
    finally:
        db.close()
    assert mid not in _match_keys("mk_case_b@goyo.test")
