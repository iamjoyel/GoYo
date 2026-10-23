"""Muting a conversation: no phone notifications, nothing else.

Mute is the gentle tool. It must not block, must not hide the conversation,
and must not touch the bell or the live WebSocket -- only the phone push, and
only for that one conversation, and only while the mute lasts. A merged
Bluetooth thread in the app uses the same row, so this is the one switch.
"""
from datetime import datetime, timedelta

from test_support_nearby import use_scratch_db

_DB = use_scratch_db(__file__)

import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from test_support_nearby import drop_scratch_db, headers, match, user  # noqa: E402

client = TestClient(main.app)


def teardown_module(module):
    drop_scratch_db(_DB)


class _Pool:
    def __init__(self):
        self.sent = []

    def submit(self, fn, tokens, kind, payload):
        self.sent.append((sorted(tokens), kind, payload))


def _phone(email, token):
    db = main.SessionLocal()
    try:
        if not db.query(main.PushDevice).filter(
                main.PushDevice.token == token).first():
            db.add(main.PushDevice(user_email=email, token=token,
                                   platform="android",
                                   created_at=main._now_str(),
                                   last_seen_at=main._now_str()))
            db.commit()
    finally:
        db.close()


def _push(monkeypatch, emails, kind, payload):
    pool = _Pool()
    monkeypatch.setattr(main, "_PUSH_SENDER", object())
    monkeypatch.setattr(main, "_PUSH_POOL", pool)
    db = main.SessionLocal()
    try:
        main._push_to_devices(db, emails, kind, payload)
    finally:
        db.close()
    return pool.sent


def test_a_muted_conversation_does_not_push(monkeypatch):
    user("mute_a@goyo.test")
    user("mute_b@goyo.test")
    _phone("mute_b@goyo.test", "tok-mute-b")
    mid = match("mute_a@goyo.test", "mute_b@goyo.test")
    r = client.put(f"/api/connect/mutes/{mid}", json={},
                   headers=headers("mute_b@goyo.test"))
    assert r.status_code == 200, r.text
    assert _push(monkeypatch, ["mute_b@goyo.test"], "message",
                 {"match_id": mid}) == []


def test_mute_is_per_conversation(monkeypatch):
    user("mute_c@goyo.test")
    user("mute_d@goyo.test")
    user("mute_e@goyo.test")
    _phone("mute_c@goyo.test", "tok-mute-c")
    quiet = match("mute_c@goyo.test", "mute_d@goyo.test")
    loud = match("mute_c@goyo.test", "mute_e@goyo.test")
    client.put(f"/api/connect/mutes/{quiet}", json={},
               headers=headers("mute_c@goyo.test"))
    sent = _push(monkeypatch, ["mute_c@goyo.test"], "message",
                 {"match_id": loud})
    assert sent and sent[0][0] == ["tok-mute-c"]
    # A match notification is not a message, and mute does not silence it.
    assert _push(monkeypatch, ["mute_c@goyo.test"], "match",
                 {"match_id": quiet})


def test_an_expired_mute_pushes_again(monkeypatch):
    user("mute_f@goyo.test")
    user("mute_g@goyo.test")
    _phone("mute_g@goyo.test", "tok-mute-g")
    mid = match("mute_f@goyo.test", "mute_g@goyo.test")
    # Phones send UTC, as the app's toUtc().toIso8601String() does.
    from datetime import timezone
    past = (datetime.now(timezone.utc) - timedelta(minutes=1)).isoformat()
    client.put(f"/api/connect/mutes/{mid}", json={"until": past},
               headers=headers("mute_g@goyo.test"))
    assert _push(monkeypatch, ["mute_g@goyo.test"], "message",
                 {"match_id": mid})


def test_unmuting_pushes_again(monkeypatch):
    user("mute_h@goyo.test")
    user("mute_i@goyo.test")
    _phone("mute_i@goyo.test", "tok-mute-i")
    mid = match("mute_h@goyo.test", "mute_i@goyo.test")
    client.put(f"/api/connect/mutes/{mid}", json={},
               headers=headers("mute_i@goyo.test"))
    r = client.delete(f"/api/connect/mutes/{mid}",
                      headers=headers("mute_i@goyo.test"))
    assert r.status_code == 200
    assert _push(monkeypatch, ["mute_i@goyo.test"], "message",
                 {"match_id": mid})


def test_a_mute_is_set_again_not_duplicated():
    user("mute_j@goyo.test")
    user("mute_k@goyo.test")
    mid = match("mute_j@goyo.test", "mute_k@goyo.test")
    for _ in range(2):
        client.put(f"/api/connect/mutes/{mid}", json={},
                   headers=headers("mute_j@goyo.test"))
    db = main.SessionLocal()
    try:
        assert db.query(main.ConnectMute).filter(
            main.ConnectMute.user_email == "mute_j@goyo.test").count() == 1
    finally:
        db.close()


def test_you_cannot_mute_someone_elses_conversation():
    user("mute_l@goyo.test")
    user("mute_m@goyo.test")
    user("mute_outsider@goyo.test")
    mid = match("mute_l@goyo.test", "mute_m@goyo.test")
    r = client.put(f"/api/connect/mutes/{mid}", json={},
                   headers=headers("mute_outsider@goyo.test"))
    assert r.status_code == 403
    assert client.put(f"/api/connect/mutes/{mid}", json={}).status_code == 401


def test_until_is_read_as_utc_whatever_the_server_clock(monkeypatch):
    user("mute_tz_a@goyo.test")
    user("mute_tz_b@goyo.test")
    mid = match("mute_tz_a@goyo.test", "mute_tz_b@goyo.test")
    from datetime import timezone
    utc_soon = (datetime.now(timezone.utc) + timedelta(hours=2))
    for sent in (utc_soon.strftime("%Y-%m-%dT%H:%M:%SZ"),
                 utc_soon.replace(tzinfo=None).isoformat(),
                 utc_soon.astimezone(timezone(timedelta(hours=5, minutes=30)))
                 .isoformat()):
        r = client.put(f"/api/connect/mutes/{mid}", json={"until": sent},
                       headers=headers("mute_tz_a@goyo.test"))
        stored = datetime.fromisoformat(r.json()["until"])
        # Stored as local time, two hours from now in every spelling.
        assert abs((stored - datetime.now()) - timedelta(hours=2)) \
            < timedelta(minutes=1), sent
    assert client.put(f"/api/connect/mutes/{mid}", json={"until": "soon"},
                      headers=headers("mute_tz_a@goyo.test")).status_code == 422
