"""Phone push notifications (`push_service.py` and the device-token routes).

A push leaves our servers and passes through Google, and Connect chats are
end-to-end encrypted -- so the one property that matters most here is what a
push is NOT allowed to say. The leak test below builds a match, a message and
an intro from payloads stuffed with a name, an email and message text, and
asserts none of it survives into the JSON we would hand to FCM. The copy for
those kinds is fixed wording on purpose; the test is what keeps it that way.

The second property is which FCM replies delete a token. Pruning is permanent
-- that phone stops getting notifications until the app re-registers -- so
`classify` prunes only on the two replies that genuinely mean "this token is
dead", and treats everything else, a 400 included, as a failure to retry.

The unit sections use only `push_service`, never the app.

The endpoint section at the bottom boots `main` to test the two routes that
store a phone's token (`/api/app/push/register` and `/unregister`). Which
account a phone belongs to decides whose notifications land on it, so it must
come from the session token and never from the body. And a token on its own
must not let one account silence another account's phone.

Same database hazard as test_feedback.py: other modules import `main` bare, so
a full-suite run must set GOYO_DATABASE_URL in the shell before pytest starts.
The guard below only protects a solo run of this file.
"""
import ast
import json
import os
import sys

import pytest

# Must run before `import main` in the endpoint section, which reads these at
# import time to pick its database.
_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_push.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import push_service  # noqa: E402
from push_service import (  # noqa: E402
    CHANNEL_CONNECT,
    CHANNEL_UPDATES,
    build_message,
    classify,
    notification_copy,
    send_all,
)

_TOKEN = "fcm-token-abc"


# ── Message shape, per kind ──────────────────────────────────────────────────

def test_match_message_has_the_exact_fcm_v1_shape():
    """The whole wire shape, pinned once, so a stray field is a test failure
    rather than something we find in FCM's error log."""
    assert build_message(_TOKEN, "match", {"match_id": 7}) == {
        "message": {
            "token": _TOKEN,
            "notification": {
                "title": "New connection",
                "body": "You have a new connection on GoYo. Say hi!",
            },
            "data": {"type": "match", "match_id": "7"},
            "android": {
                "priority": "HIGH",
                "notification": {"channel_id": CHANNEL_CONNECT},
            },
        }
    }


def test_message_is_tagged_per_chat_so_one_chat_is_one_notification():
    first = build_message(_TOKEN, "message", {"match_id": 42})["message"]
    again = build_message(_TOKEN, "message", {"match_id": 42})["message"]
    other = build_message(_TOKEN, "message", {"match_id": 43})["message"]

    assert first["notification"] == {"title": "New message",
                                     "body": "You have a new message."}
    assert first["data"] == {"type": "message", "match_id": "42"}
    assert first["android"]["priority"] == "HIGH"
    assert first["android"]["notification"] == {"channel_id": CHANNEL_CONNECT,
                                                "tag": "chat-42"}
    assert again["android"]["notification"]["tag"] == "chat-42"
    assert other["android"]["notification"]["tag"] == "chat-43"


def test_message_without_a_match_id_carries_neither_id_nor_tag():
    msg = build_message(_TOKEN, "message", {})["message"]
    assert msg["data"] == {"type": "message"}
    assert "tag" not in msg["android"]["notification"]


def test_intro_shape():
    msg = build_message(_TOKEN, "intro", {})["message"]
    assert msg["notification"] == {"title": "Someone said hi",
                                   "body": "You have a new intro message."}
    assert msg["data"] == {"type": "intro"}
    assert msg["android"] == {"priority": "HIGH",
                              "notification": {"channel_id": CHANNEL_CONNECT}}


def test_admin_notice_keeps_its_own_wording_on_the_updates_channel():
    msg = build_message(_TOKEN, "admin", {
        "title": "Closed test #2 is live",
        "body": "Thanks for testing. Update from the Play Store today.",
    })["message"]
    assert msg["notification"] == {
        "title": "Closed test #2 is live",
        "body": "Thanks for testing. Update from the Play Store today.",
    }
    assert msg["data"] == {"type": "admin"}
    assert msg["android"] == {"priority": "NORMAL",
                              "notification": {"channel_id": CHANNEL_UPDATES}}


def test_admin_title_falls_back_and_long_text_is_clipped():
    title, body, channel = notification_copy("admin", {"title": "   ",
                                                       "body": "x" * 600})
    assert title == "A note from GoYo"
    assert len(body) <= 240
    assert body.startswith("x" * 200)
    assert channel == CHANNEL_UPDATES

    long_title, _, _ = notification_copy("admin", {"title": "T" * 300})
    assert len(long_title) <= 120
    assert long_title.startswith("T" * 100)

    # No payload at all is still a sendable notice, not a crash.
    assert notification_copy("admin", {})[0] == "A note from GoYo"
    assert notification_copy("admin", None)[0] == "A note from GoYo"


def test_place_rejected_names_the_travellers_own_place():
    msg = build_message(_TOKEN, "place_rejected",
                        {"place_name": "Sunset Point",
                         "reason": "Duplicate of an existing place"})["message"]
    assert msg["notification"] == {
        "title": "Place not approved",
        "body": '"Sunset Point" wasn\'t added to the map.',
    }
    assert msg["data"] == {"type": "place_rejected"}
    assert msg["android"] == {"priority": "NORMAL",
                              "notification": {"channel_id": CHANNEL_UPDATES}}


def test_place_rejected_without_a_name_falls_back():
    _, body, _ = notification_copy("place_rejected", {"place_name": ""})
    assert body.startswith("Your place")
    assert body.endswith("wasn't added to the map.")


@pytest.mark.parametrize("kind", ["", "MATCH", "support_reply", None])
def test_an_unknown_kind_sends_nothing(kind):
    assert notification_copy(kind, {"match_id": 1}) is None
    assert build_message(_TOKEN, kind, {"match_id": 1}) is None


@pytest.mark.parametrize("kind,payload", [
    ("match", {"match_id": 7}),
    ("message", {"match_id": 7}),
    ("intro", {}),
    ("admin", {"title": "Hello", "body": "World"}),
    ("place_rejected", {"place_name": "Fort Kochi"}),
])
def test_every_data_value_is_a_string(kind, payload):
    """FCM v1 rejects the whole message with a 400 if any data value is not a
    string -- an int match_id would silently kill every push of that kind."""
    data = build_message(_TOKEN, kind, payload)["message"]["data"]
    assert data["type"] == kind
    assert all(isinstance(v, str) for v in data.values())


# ── The leak test ────────────────────────────────────────────────────────────

_NAME = "Priya Raghunathan"
_EMAIL = "priya.r@example.com"
_TEXT = "meet me at the fort gate at six"


@pytest.mark.parametrize("kind", ["match", "message", "intro"])
def test_connect_pushes_never_carry_a_name_an_email_or_text(kind):
    """Whatever the caller hands in, a Connect push says only that something
    happened. Every field a careless caller might pass is here -- the other
    traveller's card, a top-level name and address, the message text."""
    payload = {
        "match_id": 9,
        "other": {"name": _NAME, "user_name": _NAME, "email": _EMAIL,
                  "bio": _TEXT},
        "name": _NAME,
        "user_name": _NAME,
        "email": _EMAIL,
        "sender_email": _EMAIL,
        "text": _TEXT,
        "message": {"text": _TEXT},
        "title": _NAME,
        "body": _TEXT,
    }
    wire = json.dumps(build_message(_TOKEN, kind, payload), ensure_ascii=False)
    for secret in (_NAME, "Priya", "Raghunathan", _EMAIL, "example.com",
                   _TEXT, "fort gate"):
        assert secret not in wire, f"{kind} push leaked {secret!r}"


def test_a_match_id_that_is_not_an_id_is_dropped_not_stringified():
    """str() of a dict would put a whole profile into the data block."""
    msg = build_message(_TOKEN, "message",
                        {"match_id": {"name": _NAME, "email": _EMAIL}})
    wire = json.dumps(msg)
    assert _NAME not in wire and _EMAIL not in wire
    assert msg["message"]["data"] == {"type": "message"}
    assert "tag" not in msg["message"]["android"]["notification"]


@pytest.mark.parametrize("match_id", [
    f"{_NAME} {_EMAIL} {_TEXT}", "12 ", "abc", "-3", "4.5", "",
])
def test_a_match_id_that_is_text_is_dropped_too(match_id):
    """A string reaches the data block AND the notification tag, so anything
    but digits there would be a leak with an id's name on it."""
    msg = build_message(_TOKEN, "message", {"match_id": match_id})
    wire = json.dumps(msg, ensure_ascii=False)
    assert _NAME not in wire and _EMAIL not in wire and _TEXT not in wire
    assert msg["message"]["data"] == {"type": "message"}
    assert "tag" not in msg["message"]["android"]["notification"]


def test_a_match_id_of_digits_is_kept_as_text():
    msg = build_message(_TOKEN, "message", {"match_id": "42"})
    assert msg["message"]["data"]["match_id"] == "42"
    assert msg["message"]["android"]["notification"]["tag"] == "chat-42"


# ── classify: which replies delete a token ───────────────────────────────────

def _fcm_error(code: int, status: str, error_code: str | None = None) -> dict:
    details = []
    if error_code:
        details.append({
            "@type": "type.googleapis.com/google.firebase.fcm.v1.FcmError",
            "errorCode": error_code,
        })
    return {"error": {"code": code, "message": "...", "status": status,
                      "details": details}}


@pytest.mark.parametrize("status,body,expected", [
    (200, {"name": "projects/goyo/messages/0:1"}, "sent"),
    (200, None, "sent"),
    (404, _fcm_error(404, "NOT_FOUND", "UNREGISTERED"), "unregistered"),
    # NOT_FOUND alone is Google's generic "no such thing" -- a wrong project id
    # says it too. Only the UNREGISTERED verdict is about the token.
    (404, _fcm_error(404, "NOT_FOUND"), "failed"),
    (403, _fcm_error(403, "PERMISSION_DENIED", "SENDER_ID_MISMATCH"),
     "unregistered"),
    # Our credentials, not the phone's token: pruning here would empty the
    # table the day the service account loses its role.
    (403, _fcm_error(403, "PERMISSION_DENIED"), "failed"),
    # Also what FCM says about a malformed MESSAGE -- see the module docstring.
    (400, _fcm_error(400, "INVALID_ARGUMENT", "INVALID_ARGUMENT"), "failed"),
    (400, None, "failed"),
    (401, _fcm_error(401, "UNAUTHENTICATED"), "failed"),
    (429, _fcm_error(429, "RESOURCE_EXHAUSTED", "QUOTA_EXCEEDED"), "failed"),
    (500, _fcm_error(500, "INTERNAL", "INTERNAL"), "failed"),
    (503, _fcm_error(503, "UNAVAILABLE", "UNAVAILABLE"), "failed"),
    (None, None, "failed"),
])
def test_classify(status, body, expected):
    assert classify(status, body) == expected


@pytest.mark.parametrize("body", [
    None, "Not Found", ["error"], {"error": "UNREGISTERED"},
    {"error": {"details": "UNREGISTERED"}},
    {"error": {"details": ["UNREGISTERED", None, 3]}},
])
def test_a_404_without_an_fcm_error_body_keeps_the_token(body):
    """A bare 404 is also what a wrong URL returns. Without FCM saying the
    token is dead, we cannot tell the two apart, so we do not act on it."""
    assert classify(404, body) == "failed"


def test_sender_id_mismatch_counts_only_on_a_403():
    assert classify(400, _fcm_error(400, "INVALID_ARGUMENT",
                                    "SENDER_ID_MISMATCH")) == "failed"
    assert classify(500, _fcm_error(500, "INTERNAL",
                                    "UNREGISTERED")) == "failed"


# ── send_all ─────────────────────────────────────────────────────────────────

class _RecordingPost:
    """Stands in for the authorised session: records every call and answers
    from a per-token script."""

    def __init__(self, replies: dict):
        self.replies = replies
        self.calls: list[tuple[str, dict]] = []

    def __call__(self, url, json):
        self.calls.append((url, json))
        reply = self.replies[json["message"]["token"]]
        if isinstance(reply, Exception):
            raise reply
        return reply


def test_send_all_posts_each_token_to_the_v1_endpoint():
    post = _RecordingPost({
        "a": (200, {"name": "projects/goyo-app/messages/1"}),
        "b": (404, _fcm_error(404, "NOT_FOUND", "UNREGISTERED")),
        "c": (400, _fcm_error(400, "INVALID_ARGUMENT", "INVALID_ARGUMENT")),
    })
    result = send_all("goyo-app", ["a", "b", "c"], "message",
                      {"match_id": 5}, post)

    assert result == {"a": "sent", "b": "unregistered", "c": "failed"}
    assert [url for url, _ in post.calls] == [
        "https://fcm.googleapis.com/v1/projects/goyo-app/messages:send"] * 3
    assert [body for _, body in post.calls] == [
        build_message(t, "message", {"match_id": 5}) for t in ("a", "b", "c")]


def test_a_raising_post_is_a_failure_and_does_not_stop_the_others():
    post = _RecordingPost({
        "a": TimeoutError("read timed out"),
        "b": (200, {}),
        "c": ConnectionError("reset by peer"),
        "d": (404, _fcm_error(404, "NOT_FOUND", "UNREGISTERED")),
    })
    result = send_all("goyo-app", ["a", "b", "c", "d"], "match",
                      {"match_id": 1}, post)
    assert result == {"a": "failed", "b": "sent", "c": "failed",
                      "d": "unregistered"}
    assert len(post.calls) == 4


def test_a_post_that_returns_garbage_is_a_failure():
    result = send_all("goyo-app", ["a", "b"], "intro", {},
                      _RecordingPost({"a": None, "b": (200,)}))
    assert result == {"a": "failed", "b": "failed"}


def test_an_unknown_kind_posts_nothing():
    post = _RecordingPost({})
    assert send_all("goyo-app", ["a", "b"], "support_reply", {}, post) == {}
    assert post.calls == []


def test_a_token_listed_twice_is_pushed_once_and_blanks_are_skipped():
    post = _RecordingPost({"a": (200, {})})
    assert send_all("goyo-app", ["a", "", None, "a"], "match",
                    {"match_id": 1}, post) == {"a": "sent"}
    assert len(post.calls) == 1


def test_the_module_stays_pure():
    """Doctrine rule 1: no framework, no ORM, and never main. Read from the
    import statements themselves, so a docstring that names FastAPI (to say
    it is not used) cannot trip it."""
    with open(push_service.__file__, encoding="utf-8") as fh:
        tree = ast.parse(fh.read())
    imported = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            imported.update(alias.name.split(".")[0] for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.module:
            imported.add(node.module.split(".")[0])
    assert not imported & {"fastapi", "sqlalchemy", "pydantic", "starlette",
                           "main"}


# ── Endpoints: register / unregister a phone's token ─────────────────────────

import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

_ALICE = "push_alice@test.com"
_BOB = "push_bob@test.com"
# Shaped like a real FCM token: letters, digits, `_`, `-` and one `:`.
_PHONE = "cX1d9:APA91bFakeTokenForTests_abc-123"


def teardown_module(module):
    """Only ever removes the scratch path this file invented."""
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture
def devices():
    """An empty push_devices table before and after, so no test inherits a
    row another one registered."""
    def _wipe():
        db = main.SessionLocal()
        try:
            db.query(main.PushDevice).delete()
            db.commit()
        finally:
            db.close()
    _wipe()
    yield
    _wipe()


def _auth(email: str) -> dict:
    """Bearer header for `email`, creating the account on first use."""
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(main.User.email == email).first():
            db.add(main.User(user_name=email.split("@")[0], email=email,
                             role="User", status="Active"))
            db.commit()
    finally:
        db.close()
    return {"Authorization": f"Bearer {main.create_session_token(email)}"}


def _register(account=None, **body):
    """POST register as `account` (None: no session); `body` may carry keys
    the route must ignore, `email` among them."""
    body.setdefault("token", _PHONE)
    body.setdefault("platform", "android")
    return client.post("/api/app/push/register", json=body,
                       headers=_auth(account) if account else {})


def _unregister(account=None, token=_PHONE):
    return client.post("/api/app/push/unregister", json={"token": token},
                       headers=_auth(account) if account else {})


def _rows(token=_PHONE):
    db = main.SessionLocal()
    try:
        return (db.query(main.PushDevice)
                .filter(main.PushDevice.token == token).all())
    finally:
        db.close()


def test_register_without_a_session_is_401(devices):
    r = _register(None)
    assert r.status_code == 401
    assert _rows() == []


def test_the_account_comes_from_the_session_never_the_body(devices):
    """The phone belongs to whoever holds the session. An email in the body
    would let anyone route someone else's notifications to their own phone."""
    r = _register(_ALICE, platform="ios", email=_BOB, user_email=_BOB)
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}
    [row] = _rows()
    assert row.user_email == _ALICE
    assert row.platform == "ios"
    assert row.created_at and row.last_seen_at


def test_a_second_account_on_the_same_phone_re_owns_the_token(devices):
    """One phone, one row: when Bob signs in on the phone Alice used, her
    notifications must stop arriving there."""
    assert _register(_ALICE).status_code == 200
    assert _register(_BOB).status_code == 200
    [row] = _rows()
    assert row.user_email == _BOB


def test_re_registering_refreshes_last_seen_at_and_keeps_created_at(devices):
    """last_seen_at is what the retention sweep reads, so every launch must
    move it. Aged directly in the database, because _now_str() has one-second
    resolution and a sleep would make the suite slower for nothing."""
    assert _register(_ALICE).status_code == 200
    db = main.SessionLocal()
    try:
        row = db.query(main.PushDevice).filter(
            main.PushDevice.token == _PHONE).one()
        row.created_at = "2026-01-01 00:00:00"
        row.last_seen_at = "2026-01-01 00:00:00"
        db.commit()
    finally:
        db.close()

    assert _register(_ALICE).status_code == 200
    [row] = _rows()
    assert row.last_seen_at != "2026-01-01 00:00:00"
    assert row.created_at == "2026-01-01 00:00:00"


def test_a_racing_insert_of_the_same_token_ends_as_one_row(devices):
    """Two launches can both find no row and both insert. The unique token
    makes the loser's commit fail, and the loser must then take the update
    path rather than surface a 500. The race is forced by committing Bob's
    row from another session between the route's read and its insert."""
    from starlette.requests import Request
    headers = _auth(_ALICE)
    request = Request({"type": "http", "headers": [
        (b"authorization", headers["Authorization"].encode())]})
    db = main.SessionLocal()
    real_query = db.query
    raced = []

    def racing_query(*entities):
        # `is`, not ==: a column like PushDevice.id overloads == into SQL.
        if len(entities) == 1 and entities[0] is main.PushDevice and not raced:
            raced.append(True)
            other = main.SessionLocal()
            try:
                other.add(main.PushDevice(
                    token=_PHONE, user_email=_BOB, platform="ios",
                    created_at="2026-01-01 00:00:00",
                    last_seen_at="2026-01-01 00:00:00"))
                other.commit()
            finally:
                other.close()
            # The read that lost the race: it saw no row.
            return real_query(*entities).filter(main.text("0 = 1"))
        return real_query(*entities)

    db.query = racing_query
    try:
        result = main.register_push_device(
            main.PushRegisterSchema(token=_PHONE, platform="android"),
            request, db)
    finally:
        db.close()

    assert raced and result == {"status": "ok"}
    [row] = _rows()
    assert row.user_email == _ALICE
    assert row.platform == "android"
    assert row.created_at == "2026-01-01 00:00:00"


@pytest.mark.parametrize("sent,stored", [
    ("android", "android"), ("ios", "ios"), ("iOS", "ios"),
    ("windows", "android"), ("", "android"),
])
def test_platform_is_android_or_ios(devices, sent, stored):
    assert _register(_ALICE, platform=sent).status_code == 200
    [row] = _rows()
    assert row.platform == stored


@pytest.mark.parametrize("token", ["", "   ", "x" * 4097],
                         ids=["empty", "blank", "oversized"])
def test_an_empty_or_oversized_token_is_400(devices, token):
    r = _register(_ALICE, token=token)
    assert r.status_code == 400
    db = main.SessionLocal()
    try:
        assert db.query(main.PushDevice).count() == 0
    finally:
        db.close()


def test_a_token_is_stored_stripped(devices):
    assert _register(_ALICE, token=f"  {_PHONE}\n").status_code == 200
    [row] = _rows()
    assert row.token == _PHONE


def test_unregister_by_another_account_leaves_the_row(devices):
    """A token alone must not let someone silence another account's phone."""
    assert _register(_ALICE).status_code == 200
    r = _unregister(_BOB)
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}
    [row] = _rows()
    assert row.user_email == _ALICE


def test_unregister_without_a_session_is_ok_and_leaves_the_row(devices):
    """Sign-out must never get stuck on an error, even with a dead session --
    but without one there is nobody to scope the delete to, so nothing goes."""
    assert _register(_ALICE).status_code == 200
    r = _unregister(None)
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}
    assert len(_rows()) == 1


def test_the_owner_unregistering_removes_the_row(devices):
    assert _register(_ALICE).status_code == 200
    r = _unregister(_ALICE)
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}
    assert _rows() == []


def test_unregistering_an_unknown_token_is_ok(devices):
    r = _unregister(_ALICE, token="never-registered")
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}


def test_an_account_keeps_only_its_newest_phones(devices):
    """A token FCM calls malformed is kept rather than pruned (see classify),
    so without a ceiling one account could register thousands of junk tokens
    and every notification to it would queue that many sends in front of
    everyone else's. The phone registering now always survives the trim."""
    cap = main.PUSH_DEVICES_PER_ACCOUNT
    db = main.SessionLocal()
    try:
        for i in range(cap + 1):
            db.add(main.PushDevice(user_email=_ALICE, token=f"old-{i:02d}",
                                   platform="android",
                                   created_at="2026-01-01 00:00:00",
                                   last_seen_at=f"2026-01-{i + 1:02d} 00:00:00"))
        db.add(main.PushDevice(user_email=_BOB, token="bobs-phone",
                               platform="android",
                               created_at="2025-01-01 00:00:00",
                               last_seen_at="2025-01-01 00:00:00"))
        db.commit()
    finally:
        db.close()

    assert _register(_ALICE).status_code == 200

    db = main.SessionLocal()
    try:
        alices = {r.token for r in db.query(main.PushDevice)
                  .filter(main.PushDevice.user_email == _ALICE).all()}
        bobs = db.query(main.PushDevice).filter(
            main.PushDevice.user_email == _BOB).count()
    finally:
        db.close()
    assert len(alices) == cap
    assert _PHONE in alices
    # The two stalest went; the other account was never touched.
    assert "old-00" not in alices and "old-01" not in alices
    assert "old-02" in alices
    assert bobs == 1
