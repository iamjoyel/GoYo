"""Blocks made offline, synced when the phone is online.

A Nearby block is enforced on the phone the moment it is made; this is what
happens when that phone next reaches the server:

* the upload is idempotent -- a queue that resends after a dropped response
  must not create a second row or a second Connect block;
* a key that belongs to an account blocks that account on Connect too, so the
  person cannot simply carry on there;
* the list the phone downloads covers every active key of every account it
  blocked -- on Nearby or on Connect -- so a new phone stays blocked;
* signals ride along only with a block the person made, from a fixed
  vocabulary, as counts -- never content, never "who was near whom".
"""
from test_support_nearby import use_scratch_db

_DB = use_scratch_db(__file__)

import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from test_support_nearby import (drop_scratch_db, ensure_ca,  # noqa: E402
                                 headers, keys, register, user)

client = TestClient(main.app)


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


def test_blocking_a_registered_key_also_blocks_the_account_on_connect():
    user("blk_me@goyo.test")
    user("blk_them@goyo.test")
    register(client, "blk_them@goyo.test", keys(80))
    r = _block("blk_me@goyo.test", keys(80).ed_hex)
    assert r.status_code == 200, r.text
    rows = _rows(main.NearbyBlock, blocker_email="blk_me@goyo.test")
    assert [(x.blocked_key, x.blocked_email) for x in rows] == [
        (keys(80).ed_hex, "blk_them@goyo.test")]
    assert len(_rows(main.ConnectBlock, blocker_email="blk_me@goyo.test",
                     blocked_email="blk_them@goyo.test")) == 1


def test_a_replayed_upload_changes_nothing():
    user("blk_replay@goyo.test")
    user("blk_replay_them@goyo.test")
    register(client, "blk_replay_them@goyo.test", keys(81))
    for _ in range(3):
        assert _block("blk_replay@goyo.test", keys(81).ed_hex).status_code == 200
    assert len(_rows(main.NearbyBlock, blocker_email="blk_replay@goyo.test")) == 1
    assert len(_rows(main.ConnectBlock,
                     blocker_email="blk_replay@goyo.test")) == 1


def test_an_unknown_key_is_still_blocked_without_an_account():
    user("blk_unknown@goyo.test")
    r = _block("blk_unknown@goyo.test", "cd" * 32)
    assert r.status_code == 200
    rows = _rows(main.NearbyBlock, blocker_email="blk_unknown@goyo.test")
    assert rows[0].blocked_email is None
    assert _rows(main.ConnectBlock, blocker_email="blk_unknown@goyo.test") == []


def test_blocking_your_own_key_is_ignored():
    user("blk_self@goyo.test")
    register(client, "blk_self@goyo.test", keys(82))
    assert _block("blk_self@goyo.test", keys(82).ed_hex).status_code == 200
    assert _rows(main.NearbyBlock, blocker_email="blk_self@goyo.test") == []


def test_the_download_covers_the_blocked_persons_new_phone():
    user("blk_dl@goyo.test")
    user("blk_dl_them@goyo.test")
    register(client, "blk_dl_them@goyo.test", keys(83))
    _block("blk_dl@goyo.test", keys(83).ed_hex)
    # They get a new phone after the block.
    register(client, "blk_dl_them@goyo.test", keys(84))
    got = client.get("/api/nearby/blocks", headers=headers("blk_dl@goyo.test"))
    assert got.status_code == 200
    assert set(got.json()["keys"]) >= {keys(83).ed_hex, keys(84).ed_hex}
    assert "@" not in got.text


def test_a_connect_block_reaches_nearby_too():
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
    got = client.get("/api/nearby/blocks", headers=headers("blk_c@goyo.test"))
    assert keys(85).ed_hex in got.json()["keys"]


def test_being_blocked_does_not_hand_you_the_blockers_keys():
    user("blk_victim@goyo.test")
    user("blk_pest@goyo.test")
    register(client, "blk_victim@goyo.test", keys(86))
    register(client, "blk_pest@goyo.test", keys(87))
    _block("blk_victim@goyo.test", keys(87).ed_hex)
    got = client.get("/api/nearby/blocks", headers=headers("blk_pest@goyo.test"))
    assert keys(86).ed_hex not in got.json()["keys"]


def test_unblocking_removes_the_nearby_block_only():
    user("blk_undo@goyo.test")
    user("blk_undo_them@goyo.test")
    register(client, "blk_undo_them@goyo.test", keys(88))
    _block("blk_undo@goyo.test", keys(88).ed_hex)
    r = client.delete(f"/api/nearby/blocks/{keys(88).ed_hex}",
                      headers=headers("blk_undo@goyo.test"))
    assert r.status_code == 200
    assert _rows(main.NearbyBlock, blocker_email="blk_undo@goyo.test") == []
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


def test_malformed_keys_and_oversized_batches_are_refused():
    user("blk_bad@goyo.test")
    assert _block("blk_bad@goyo.test", "XYZ").status_code == 422
    assert _block("blk_bad@goyo.test",
                  *[f"{i:064x}" for i in range(51)]).status_code == 422
    assert client.post("/api/nearby/blocks",
                       json={"blocks": []}).status_code == 401
