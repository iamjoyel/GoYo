"""Muting a conversation: nothing rings for it, and nothing else changes.

Mute is the gentle tool. It must not block and must not hide the conversation:
the message arrives, the open app hears of it, and the chat list counts it. But
there is no push and no bell row, and the live event says that it is quiet, so
that the app raises no number for it. Only for that one conversation, and only
while the mute lasts. A merged Bluetooth thread in the app uses the same row,
so this is the one switch.
"""
import json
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


# ── The bell, the live event and the list ────────────────────────────────────

def _say(monkeypatch, sender, reader, mid):
    """Send a message; (reader's bell rows about messages, live events to them,
    pushes)."""
    pool, live = _Pool(), []
    monkeypatch.setattr(main, "_PUSH_SENDER", object())
    monkeypatch.setattr(main, "_PUSH_POOL", pool)
    monkeypatch.setattr(main._connect_ws, "push",
                        lambda who, event: live.append((who, event)))
    r = client.post(f"/api/connect/chat/{mid}/messages", headers=headers(sender),
                    json={"sender_email": sender, "text": "hello"})
    assert r.status_code == 200, r.text
    return (_bell(reader), [e for who, e in live
                            if who == reader and e["type"] == "message"],
            pool.sent)


def _bell(reader):
    with main.SessionLocal() as db:
        return [json.loads(p)["match_id"] for (p,) in
                db.query(main.ConnectNotification.payload).filter(
                    main.ConnectNotification.user_email == reader,
                    main.ConnectNotification.type == "message")
                .order_by(main.ConnectNotification.id)]


def _pair(a, b):
    user(a)
    user(b)
    _phone(b, f"tok-{b}")
    return match(a, b)


def test_a_muted_conversation_leaves_no_bell_row_and_says_that_it_is_quiet(
        monkeypatch):
    a, b = "quiet_a@goyo.test", "quiet_b@goyo.test"
    mid = _pair(a, b)
    client.put(f"/api/connect/mutes/{mid}", json={}, headers=headers(b))
    bells, live, pushes = _say(monkeypatch, a, b, mid)
    assert (bells, pushes) == ([], [])
    # It arrives all the same.
    assert [(e["quiet"], e["message"]["text"]) for e in live] == [(True, "hello")]
    # The other person did not mute it.
    bells, live, _ = _say(monkeypatch, b, a, mid)
    assert bells == [mid] and [e["quiet"] for e in live] == [False]


def test_a_mute_that_has_ended_rings_again(monkeypatch):
    a, b = "ended_a@goyo.test", "ended_b@goyo.test"
    mid = _pair(a, b)
    client.put(f"/api/connect/mutes/{mid}", json={}, headers=headers(b))
    with main.SessionLocal() as db:
        db.query(main.ConnectMute).filter_by(match_id=mid).update(
            {"until": (datetime.now() - timedelta(seconds=1)).isoformat()})
        db.commit()
    bells, live, pushes = _say(monkeypatch, a, b, mid)
    assert bells == [mid] and not live[0]["quiet"] and len(pushes) == 1


def test_muting_clears_what_is_waiting_in_the_bell_for_that_chat_alone(
        monkeypatch):
    a, b, c = "clear_a@goyo.test", "clear_b@goyo.test", "clear_c@goyo.test"
    mid, other = _pair(a, b), _pair(c, b)
    _say(monkeypatch, a, b, mid)
    _say(monkeypatch, c, b, other)
    with main.SessionLocal() as db:       # one whose number starts the same
        db.add(main.ConnectNotification(
            user_email=b, type="message", created_at=main._now_str(),
            payload=json.dumps({"match_id": int(f"{mid}0"), "text": "x"})))
        db.commit()
    client.put(f"/api/connect/mutes/{mid}", json={}, headers=headers(b))
    assert _bell(b) == [other, int(f"{mid}0")]
    client.delete(f"/api/connect/mutes/{mid}", headers=headers(b))
    assert _bell(b) == [other, int(f"{mid}0")]


def test_the_chat_list_says_what_is_muted(monkeypatch):
    a, b, c = "list_a@goyo.test", "list_b@goyo.test", "list_c@goyo.test"
    mid, other = _pair(a, b), _pair(c, b)

    def muted():
        rows = client.get(f"/api/connect/matches/{b}",
                          headers=headers(b)).json()["matches"]
        return {m["match_id"]: m["muted"] for m in rows}

    assert muted() == {mid: False, other: False}
    client.put(f"/api/connect/mutes/{mid}", json={}, headers=headers(b))
    _say(monkeypatch, a, b, mid)
    assert muted() == {mid: True, other: False}
    with main.SessionLocal() as db:
        db.query(main.ConnectMute).filter_by(match_id=mid).update(
            {"until": (datetime.now() - timedelta(seconds=1)).isoformat()})
        db.commit()
    assert muted() == {mid: False, other: False}


def test_a_mute_can_say_for_how_many_hours(monkeypatch):
    a, b = "hours_a@goyo.test", "hours_b@goyo.test"
    mid = _pair(a, b)

    def put(**body):
        return client.put(f"/api/connect/mutes/{mid}", json=body,
                          headers=headers(b))
    before = datetime.now()
    r = put(hours=8)
    assert r.status_code == 200, r.text
    assert before < datetime.fromisoformat(r.json()["until"]) - timedelta(
        hours=8) < datetime.now()
    assert _say(monkeypatch, a, b, mid)[0] == []
    assert put(hours=None).json()["until"] is None
    for odd in (0, -1, "x", 1e300):
        assert put(hours=odd).status_code == 422, odd


def test_a_match_in_lower_case_of_an_account_with_capitals(monkeypatch):
    # An offline "Add on Connect" makes them so.
    a, b = "lower_a@goyo.test", "Lower_B@goyo.test"
    mid = _pair(a, b)
    with main.SessionLocal() as db:
        db.query(main.ConnectMatch).filter_by(id=mid).update(
            {"user_a": a, "user_b": b.lower()})
        db.commit()
    for call in (lambda u, h: client.put(u, json={}, headers=h),
                 lambda u, h: client.delete(u, headers=h)):
        r = call(f"/api/connect/mutes/{mid}", headers(b))
        assert r.status_code == 200, r.text


def test_an_account_spelled_with_capitals_can_mute(monkeypatch):
    a, b = "caps_a@goyo.test", "Caps_B@goyo.test"
    mid = _pair(a, b)
    r = client.put(f"/api/connect/mutes/{mid}", json={}, headers=headers(b))
    assert r.status_code == 200, r.text
    bells, live, _ = _say(monkeypatch, a, b, mid)
    assert bells == []
    assert client.delete(f"/api/connect/mutes/{mid}",
                         headers=headers(b)).status_code == 200
    bells, _, _ = _say(monkeypatch, a, b, mid)
    assert bells == [mid]
