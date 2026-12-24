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

The integration section after it drives the five routes that notify someone
and checks what would reach FCM: who is pushed (Active, notifications on),
who is not, which replies prune a token, and that no failure in the push path
-- no credential, a raising sender, a refusing pool -- ever costs the request.

The revocation section at the end checks that a registration does not outlive
what it belongs to: a revoked session (logout, suspension) takes the account's
phones with it, and so does the purge of a deleted account.

Same database hazard as test_feedback.py: other modules import `main` bare, so
a full-suite run must set GOYO_DATABASE_URL in the shell before pytest starts.
The guard below only protects a solo run of this file.
"""
import ast
import base64
import json
import logging
import os
import random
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


def test_a_trip_push_is_a_message_push_that_says_it_is_a_trip():
    """Beside its wording only `kind` is new, which an app already installed
    does not read: `type` and `match_id` open the chat there as ever."""
    trip = build_message(_TOKEN, "message", {"match_id": 42, "kind": "trip"})
    assert trip == {
        "message": {
            "token": _TOKEN,
            "notification": {"title": "Someone shared a trip with you",
                             "body": ""},
            "data": {"type": "message", "match_id": "42", "kind": "trip"},
            "android": {
                "priority": "HIGH",
                "notification": {"channel_id": CHANNEL_CONNECT,
                                 "tag": "chat-42"},
            },
        }
    }


@pytest.mark.parametrize("kind", [None, "", "TRIP", "trip ", 7, True, ["trip"],
                                  {"trip": 1}, "group_message"])
def test_a_message_push_passes_on_no_other_kind(kind):
    assert build_message(_TOKEN, "message", {"match_id": 42, "kind": kind}) == (
        build_message(_TOKEN, "message", {"match_id": 42}))


def test_only_a_message_can_be_a_trip():
    assert build_message(_TOKEN, "match", {"match_id": 7, "kind": "trip"}) == (
        build_message(_TOKEN, "match", {"match_id": 7}))


def test_a_match_asked_for_by_a_link_says_which_trip_and_nothing_else():
    ref = "Abc_-123" * 3
    plain = build_message(_TOKEN, "match", {"match_id": 7})
    asked = build_message(_TOKEN, "match", {"match_id": 7, "trip_ref": ref})
    assert asked["message"]["data"] == {
        "type": "match", "match_id": "7", "trip_ref": ref}
    asked["message"]["data"].pop("trip_ref")
    assert asked == plain
    for odd in ("a trip to Skye", 7, None, "", {"ref": ref}, "é" * 20):
        assert build_message(
            _TOKEN, "match", {"match_id": 7, "trip_ref": odd}) == plain
    # A message has no use for one.
    assert build_message(_TOKEN, "message", {"match_id": 7, "trip_ref": ref}) == (
        build_message(_TOKEN, "message", {"match_id": 7}))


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


# ── GoYo Chat Support (case-support, 2026-12-06) ─────────────────────────────

_REF = "aB3_-xYz0123456789ABcd"


def test_a_support_push_names_the_sender_and_says_nothing_else():
    msg = build_message(_TOKEN, "support", {
        "title": "GoYo Team", "ref": _REF, "text": "your photo was removed",
        "body": "your photo was removed", "email": "x@example.com",
        "case_ref": "GY-ABCDEF", "place_name": "Fort Kochi"})["message"]
    assert msg["notification"] == {"title": "GoYo Team",
                                   "body": "Sent you a message."}
    assert msg["data"] == {"type": "support", "ref": _REF}
    assert msg["android"] == {
        "priority": "NORMAL",
        "notification": {"channel_id": CHANNEL_UPDATES,
                         "tag": f"support-{_REF}"}}


def test_a_support_push_falls_back_to_goyo_chat_support_and_is_clipped():
    assert notification_copy("support", {})[:2] == (
        "GoYo Chat Support", "Sent you a message.")
    assert notification_copy("support", None)[0] == "GoYo Chat Support"
    assert len(notification_copy("support", {"title": "T" * 200})[0]) <= 60


@pytest.mark.parametrize("ref", ["general", "a" * 16, "Z9_-" * 10])
def test_a_support_ref_is_passed_on(ref):
    msg = build_message(_TOKEN, "support", {"ref": ref})["message"]
    assert msg["data"] == {"type": "support", "ref": ref}


@pytest.mark.parametrize("ref", [None, 7, True, "short", "GY-ABCDEF",
                                 "has a space in it, see", "x" * 41,
                                 "../../etc/passwd0000", "café-café-café-café"])
def test_a_support_ref_that_is_not_one_is_dropped(ref):
    msg = build_message(_TOKEN, "support", {"ref": ref})["message"]
    assert msg["data"] == {"type": "support"}
    assert "tag" not in msg["android"]["notification"]


@pytest.mark.parametrize("kind", ["", "MATCH", "support_reply", None])
def test_an_unknown_kind_sends_nothing(kind):
    assert notification_copy(kind, {"match_id": 1}) is None
    assert build_message(_TOKEN, kind, {"match_id": 1}) is None


@pytest.mark.parametrize("kind,payload", [
    ("match", {"match_id": 7}),
    ("message", {"match_id": 7}),
    ("message", {"match_id": 7, "kind": "trip"}),
    ("intro", {}),
    ("admin", {"title": "Hello", "body": "World"}),
    ("place_rejected", {"place_name": "Fort Kochi"}),
    ("support", {"title": "GoYo Team", "ref": "general"}),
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


@pytest.mark.parametrize("kind, about", [
    ("match", None), ("message", None), ("message", "trip"), ("intro", None),
    ("connection_request", None)])
def test_connect_pushes_never_carry_a_name_an_email_or_text(kind, about):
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
        "kind": about,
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


_GROUP_REF = "Zk3_-" * 4 + "aB"           # the shape of token_urlsafe(16)


@pytest.mark.parametrize("kind,title,body,tag", [
    ("group_invite", "Group invitation", "You have been invited to a group.",
     f"group-invite-{_GROUP_REF}"),
    ("group_message", "New group message",
     "You have a new message in a group.", f"group-{_GROUP_REF}"),
])
def test_a_group_push_is_the_same_whatever_it_is_about(kind, title, body, tag):
    """The payload a careless caller might pass; only the ref gets through."""
    payload = {"ref": _GROUP_REF, "match_id": 9, "title": _NAME, "body": _TEXT,
               "name": _NAME, "email": _EMAIL, "text": _TEXT, "type": _TEXT}
    assert build_message(_TOKEN, kind, payload) == {
        "message": {
            "token": _TOKEN,
            "notification": {"title": title, "body": body},
            "data": {"type": "intro", "kind": kind, "ref": _GROUP_REF},
            "android": {
                "priority": "HIGH",
                "notification": {"channel_id": CHANNEL_CONNECT, "tag": tag},
            },
        }
    }


@pytest.mark.parametrize("kind", ["group_invite", "group_message"])
@pytest.mark.parametrize("ref", [None, 7, True, "", "general", "short",
                                 "has a space in it, see", "x" * 41,
                                 "x" * 22 + "\n", "../../etc/passwd0000",
                                 "caf\u00e9-caf\u00e9-caf\u00e9-caf\u00e9", ["x" * 22]])
def test_a_group_ref_that_is_not_one_is_dropped(kind, ref):
    msg = build_message(_TOKEN, kind, {"ref": ref})["message"]
    assert msg["data"] == {"type": "intro", "kind": kind}
    assert "tag" not in msg["android"]["notification"]
    assert build_message(_TOKEN, kind, None)["message"] == msg


def test_a_connection_request_is_the_same_whoever_it_is_from():
    """Not even that there is more to know: no id, count or star gets through."""
    payload = {"ref": _GROUP_REF, "match_id": 9, "title": _NAME, "body": _TEXT,
               "name": _NAME, "email": _EMAIL, "count": 3, "starred": True,
               "kind": _TEXT, "type": _TEXT}
    for given in (payload, {}, None):
        assert build_message(_TOKEN, "connection_request", given) == {
            "message": {
                "token": _TOKEN,
                "notification": {
                    "title": "New connection request",
                    "body": "Someone would like to connect with you."},
                "data": {"type": "intro", "kind": "connection_request"},
                "android": {
                    "priority": "HIGH",
                    "notification": {"channel_id": CHANNEL_CONNECT,
                                     "tag": "connection-request"},
                },
            }
        }


@pytest.mark.parametrize("kind", ["group_invite", "group_message",
                                  "connection_request"])
def test_a_group_push_opens_the_chats_list_in_an_app_already_installed(kind):
    """Its `type` has to be one that openFromNotification in the app's
    app_routing.dart has always known, and one it does not look for a chat
    under. Anything newer would leave the tap where it was."""
    routing = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..",
                           "flutter_app", "lib", "services", "app_routing.dart")
    data = build_message(_TOKEN, kind, {"ref": _GROUP_REF})["message"]["data"]
    assert data["type"] in ("match", "message", "intro", "place_rejected",
                            "support", "admin")
    with open(routing, encoding="utf-8") as source:
        case = source.read().split(f"case '{data['type']}':")[1]
    assert "goToChatsList();" in case.split("return ")[0]
    assert all(isinstance(v, str) for v in data.values())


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
    return {"Authorization": f"Bearer {main.create_session_token(email, amr='otp')}"}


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
    """last_seen_at is what the retention sweep reads, so every registration
    must move it -- the app's daily one (since 1.0.0+41) is what keeps a
    phone in use alive. Aged directly in the database, because _now_str() has one-second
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


# ── Integration: the five notification sources reach phones ──────────────────
#
# Two seams, and everything between them is the real code. `_PUSH_SENDER`
# becomes a fake that records each FCM body instead of calling Google, and
# `_PUSH_POOL` runs every job inline, so when a route returns its pushes are
# already "sent" and any dead token already pruned -- no thread to race, no
# sleep. The token query, the Active and notif_device filters, push_service's
# message builder and the pruning all run as they do in production.

_PROJECT = "test-project"
_FCM_URL = f"https://fcm.googleapis.com/v1/projects/{_PROJECT}/messages:send"
_FCM_OK = (200, {"name": f"projects/{_PROJECT}/messages/1"})
_FCM_DEAD = (404, _fcm_error(404, "NOT_FOUND", "UNREGISTERED"))
_FCM_DOWN = (503, _fcm_error(503, "UNAVAILABLE"))

_SENDER = "push_sender@test.com"
_RECIPIENT = "push_recipient@test.com"
_NOTICE_ADMIN = "push_admin@test.com"


class _InlinePool:
    """Runs a submitted job on the spot, and counts the jobs."""

    def __init__(self):
        self.jobs = 0

    def submit(self, fn, *a, **kw):
        self.jobs += 1
        fn(*a, **kw)


class _RefusingPool:
    """What a pool says once the interpreter is shutting down."""

    def submit(self, fn, *a, **kw):
        raise RuntimeError("cannot schedule new futures after interpreter shutdown")


class _FakeFcm:
    """The `post` half of the (project_id, post) pair: records every send and
    answers per token -- 200 unless `replies` says otherwise, and an
    Exception in `replies` is raised the way a timeout would be."""

    def __init__(self):
        self.urls: list[str] = []
        self.bodies: list[dict] = []
        self.replies: dict = {}

    def post(self, url, body):
        self.urls.append(url)
        self.bodies.append(body)
        reply = self.replies.get(body["message"]["token"], _FCM_OK)
        if isinstance(reply, Exception):
            raise reply
        return reply

    @property
    def pushed(self) -> list[tuple[str, str]]:
        """(token, data.type) per send, in order."""
        return [(b["message"]["token"], b["message"]["data"]["type"])
                for b in self.bodies]


@pytest.fixture
def fcm(devices, monkeypatch):
    fake = _FakeFcm()
    monkeypatch.setattr(main, "_PUSH_SENDER", (_PROJECT, fake.post))
    monkeypatch.setattr(main, "_PUSH_POOL", _InlinePool())
    return fake


def _account(email, *, status="Active", notif_device=True, role="User"):
    """`email` as an account in exactly this state. Set every time, because
    accounts outlive a test and the next one must not inherit a suspension."""
    db = main.SessionLocal()
    try:
        user = db.query(main.User).filter(main.User.email == email).first()
        if user is None:
            db.add(main.User(user_name=email.split("@")[0], email=email))
            db.commit()
            user = db.query(main.User).filter(main.User.email == email).one()
        # After the insert, so an explicit None really is stored as NULL
        # rather than replaced by the column default.
        user.status, user.notif_device, user.role = status, notif_device, role
        db.commit()
    finally:
        db.close()


def _phone(email, token):
    """A registered phone, written straight to the table so each test says
    exactly which phones exist. Stored lower-cased, as the route stores it."""
    db = main.SessionLocal()
    try:
        db.add(main.PushDevice(user_email=email.lower(), token=token,
                               platform="android", created_at=main._now_str(),
                               last_seen_at=main._now_str()))
        db.commit()
    finally:
        db.close()


def _tokens_of(email) -> set:
    db = main.SessionLocal()
    try:
        return {r.token for r in db.query(main.PushDevice)
                .filter(main.PushDevice.user_email == email.lower()).all()}
    finally:
        db.close()


def _match(a, b) -> int:
    """The match between a and b, created if need be."""
    x, y = sorted([a, b])
    db = main.SessionLocal()
    try:
        m = (db.query(main.ConnectMatch)
             .filter(main.ConnectMatch.user_a == x,
                     main.ConnectMatch.user_b == y).first())
        if m is None:
            m = main.ConnectMatch(user_a=x, user_b=y, created_at=main._now_str())
            db.add(m)
            db.commit()
        return m.id
    finally:
        db.close()


def _send_message(match_id, text="see you at the fort gate at six"):
    return client.post(f"/api/connect/chat/{match_id}/messages",
                       json={"sender_email": _SENDER, "text": text},
                       headers=_auth(_SENDER))


def _connect_profile(email, *, shadowbanned=False):
    db = main.SessionLocal()
    try:
        user = db.query(main.User).filter(main.User.email == email).one()
        p = (db.query(main.ConnectProfile)
             .filter(main.ConnectProfile.user_email == email).first())
        if p is None:
            p = main.ConnectProfile(user_email=email, display_name="Traveller",
                                    age=30, gender="other", home_lat=1,
                                    home_lon=1, discoverable=True,
                                    created_at=main._now_str())
            db.add(p)
        p.user_id, p.shadowbanned = user.id, shadowbanned
        db.commit()
    finally:
        db.close()


def _handle(email):
    """The opaque profile handle Connect routes name a traveller by."""
    db = main.SessionLocal()
    try:
        p = (db.query(main.ConnectProfile)
             .filter(main.ConnectProfile.user_email == email).one())
        return main._public_id_for(db, p)
    finally:
        db.close()


def _fresh_pair(a, b):
    """No swipes, match or intro between a and b yet, in either direction."""
    x, y = sorted([a, b])
    db = main.SessionLocal()
    try:
        for from_col, to_col in (
                (main.SwipeAction.swiper_email, main.SwipeAction.target_email),
                (main.IntroMessage.sender_email, main.IntroMessage.target_email)):
            (db.query(from_col.class_)
               .filter(from_col.in_([a, b]), to_col.in_([a, b]))
               .delete(synchronize_session=False))
        (db.query(main.ConnectMatch)
           .filter(main.ConnectMatch.user_a == x, main.ConnectMatch.user_b == y)
           .delete(synchronize_session=False))
        db.commit()
    finally:
        db.close()


def _admin() -> dict:
    _account(_NOTICE_ADMIN, role="Admin")
    return _auth(_NOTICE_ADMIN)


# The message route, end to end.

def test_a_chat_message_pushes_the_other_persons_phone_once(fcm):
    _account(_SENDER)
    _account(_RECIPIENT)
    _phone(_RECIPIENT, "recipient-phone")
    _phone(_SENDER, "sender-phone")
    match_id = _match(_SENDER, _RECIPIENT)

    r = _send_message(match_id, text="meet me at the fort gate at six")
    assert r.status_code == 200, r.text

    # Not the sender's own phone: they are the one who wrote it.
    assert fcm.pushed == [("recipient-phone", "message")]
    assert fcm.urls == [_FCM_URL]
    assert fcm.bodies[0]["message"]["data"] == {"type": "message",
                                                "match_id": str(match_id)}
    assert "fort gate" not in json.dumps(fcm.bodies)


def test_a_traveller_who_turned_phone_notifications_off_gets_none(fcm):
    _account(_SENDER)
    _account(_RECIPIENT, notif_device=False)
    _phone(_RECIPIENT, "recipient-phone")
    r = _send_message(_match(_SENDER, _RECIPIENT))
    assert r.status_code == 200, r.text
    assert fcm.bodies == []


def test_a_suspended_account_gets_nothing(fcm):
    _account(_SENDER)
    _account(_RECIPIENT, status="Suspended")
    _phone(_RECIPIENT, "recipient-phone")
    r = _send_message(_match(_SENDER, _RECIPIENT))
    assert r.status_code == 200, r.text
    assert fcm.bodies == []


def test_a_dead_token_is_pruned_and_a_failing_one_is_kept(fcm):
    """Only FCM's "this token is dead" deletes a row (see classify). A 503 is
    this send failing, not the phone -- the next notification tries again."""
    _account(_SENDER)
    _account(_RECIPIENT)
    for token in ("live-phone", "dead-phone", "flaky-phone"):
        _phone(_RECIPIENT, token)
    fcm.replies = {"dead-phone": _FCM_DEAD, "flaky-phone": _FCM_DOWN}

    r = _send_message(_match(_SENDER, _RECIPIENT))
    assert r.status_code == 200, r.text

    assert sorted(t for t, _ in fcm.pushed) == ["dead-phone", "flaky-phone",
                                                "live-phone"]
    assert _tokens_of(_RECIPIENT) == {"flaky-phone", "live-phone"}


# The team-notice route, end to end.

def test_a_team_notice_reaches_every_registered_traveller(fcm):
    _account(_SENDER)
    _account(_RECIPIENT)
    _account("push_quiet@test.com", notif_device=False)
    _account("push_suspended@test.com", status="Suspended")
    _phone(_SENDER, "sender-phone")
    _phone(_RECIPIENT, "recipient-phone")
    _phone("push_quiet@test.com", "quiet-phone")
    _phone("push_suspended@test.com", "suspended-phone")

    r = client.post("/api/admin/notices",
                    json={"title": "Closed test #2 is live",
                          "body": "Update from the Play Store today."},
                    headers=_admin())
    assert r.status_code == 200, r.text

    assert sorted(fcm.pushed) == [("recipient-phone", "admin"),
                                  ("sender-phone", "admin")]
    for body in fcm.bodies:
        assert body["message"]["notification"] == {
            "title": "Closed test #2 is live",
            "body": "Update from the Play Store today.",
        }


def test_a_notice_to_one_traveller_pushes_only_their_phone(fcm):
    _account(_SENDER)
    _account(_RECIPIENT)
    _phone(_SENDER, "sender-phone")
    _phone(_RECIPIENT, "recipient-phone")
    r = client.post("/api/admin/notices",
                    json={"title": "About your report", "email": _RECIPIENT},
                    headers=_admin())
    assert r.status_code == 200, r.text
    assert fcm.pushed == [("recipient-phone", "admin")]


# The other three sources.

def test_a_new_match_pushes_both_travellers(fcm):
    _account(_SENDER)
    _account(_RECIPIENT)
    _connect_profile(_SENDER)
    _connect_profile(_RECIPIENT)
    _fresh_pair(_SENDER, _RECIPIENT)
    _phone(_SENDER, "sender-phone")
    _phone(_RECIPIENT, "recipient-phone")
    db = main.SessionLocal()
    try:
        # They liked back first, so this like is the one that matches.
        db.add(main.SwipeAction(swiper_email=_RECIPIENT, target_email=_SENDER,
                                action="like", created_at=main._now_str(),
                                source="deck"))
        db.commit()
    finally:
        db.close()

    r = client.post("/api/connect/swipe",
                    json={"swiper_email": _SENDER, "target_id": _handle(_RECIPIENT),
                          "action": "like"},
                    headers=_auth(_SENDER))
    assert r.status_code == 200, r.text
    assert r.json()["matched"] is True

    assert sorted(fcm.pushed) == [("recipient-phone", "match"),
                                  ("sender-phone", "match")]
    for body in fcm.bodies:
        assert body["message"]["data"] == {"type": "match",
                                           "match_id": str(r.json()["match_id"])}


@pytest.mark.parametrize("shadowbanned", [False, True],
                         ids=["sender-in-good-standing", "sender-shadowbanned"])
def test_an_intro_pushes_the_recipient_unless_the_sender_is_shadowbanned(
        fcm, shadowbanned):
    """A shadowbanned sender sees a normal "sent" and nobody hears anything:
    the bell row is withheld, and so is the push."""
    _account(_SENDER)
    _account(_RECIPIENT)
    _connect_profile(_SENDER, shadowbanned=shadowbanned)
    _connect_profile(_RECIPIENT)
    _fresh_pair(_SENDER, _RECIPIENT)
    _phone(_RECIPIENT, "recipient-phone")

    r = client.post("/api/connect/intro",
                    json={"sender_email": _SENDER, "target_id": _handle(_RECIPIENT),
                          "text": "hello from the fort gate"},
                    headers=_auth(_SENDER))
    assert r.status_code == 200, r.text

    if shadowbanned:
        assert fcm.bodies == []
    else:
        assert fcm.pushed == [("recipient-phone", "intro")]
        assert "fort gate" not in json.dumps(fcm.bodies)


def test_a_rejected_place_pushes_the_traveller_who_added_it(fcm):
    _account(_RECIPIENT)
    _phone(_RECIPIENT, "recipient-phone")
    db = main.SessionLocal()
    try:
        place = main.Place(latitude=random.uniform(-60, -50),
                           longitude=random.uniform(150, 160),
                           place_name="Sunset Point", status="pending",
                           created_by=_RECIPIENT)
        db.add(place)
        db.commit()
        place_id = place.id
    finally:
        db.close()

    r = client.put(f"/api/admin/places/{place_id}/status",
                   json={"status": "rejected",
                         "rejection_reason": "Duplicate of an existing place"},
                   headers=_admin())
    assert r.status_code == 200, r.text

    assert fcm.pushed == [("recipient-phone", "place_rejected")]
    assert fcm.bodies[0]["message"]["notification"]["body"] == \
        '"Sunset Point" wasn\'t added to the map.'


# _push_to_devices's own edges.

def test_a_notification_setting_never_saved_counts_as_on(fcm):
    """NULL is an account older than the column, whose default is on."""
    _account(_RECIPIENT, notif_device=None)
    _phone(_RECIPIENT, "recipient-phone")
    db = main.SessionLocal()
    try:
        main._push_to_devices(db, [_RECIPIENT], "intro", {})
    finally:
        db.close()
    assert fcm.pushed == [("recipient-phone", "intro")]


def test_addresses_match_whatever_their_case_and_blanks_are_dropped(fcm):
    """push_devices is lower-cased; an older users row may not be. A place
    with no contributor hands over None, which must be a no-op, not an error."""
    mixed = "Push_Mixed@Test.com"
    _account(mixed)
    _phone(mixed, "mixed-phone")
    db = main.SessionLocal()
    try:
        main._push_to_devices(db, [" PUSH_MIXED@test.com ", None, "", "   "],
                              "intro", {})
        assert fcm.pushed == [("mixed-phone", "intro")]
        main._push_to_devices(db, [None, "", "   "], "intro", {})
        main._push_to_devices(db, [], "intro", {})
    finally:
        db.close()
    assert len(fcm.bodies) == 1
    assert main._PUSH_POOL.jobs == 1


def test_a_failing_token_lookup_is_swallowed(fcm):
    class _BrokenSession:
        def query(self, *a, **kw):
            raise RuntimeError("database is locked")

        def rollback(self):
            raise RuntimeError("still locked")

    assert main._push_to_devices(_BrokenSession(), [_RECIPIENT], "message",
                                 {"match_id": 1}) is None
    assert fcm.bodies == []


# Degrade, never fail.

def test_without_a_credential_nothing_is_sent_and_chat_still_works(
        devices, monkeypatch):
    pool = _InlinePool()
    monkeypatch.setattr(main, "_PUSH_SENDER", None)
    monkeypatch.setattr(main, "_PUSH_POOL", pool)
    _account(_SENDER)
    _account(_RECIPIENT)
    _phone(_RECIPIENT, "recipient-phone")

    r = _send_message(_match(_SENDER, _RECIPIENT))
    assert r.status_code == 200, r.text
    assert pool.jobs == 0
    # A job already queued when the sender went away is a no-op too.
    assert main._deliver_push(["recipient-phone"], "message",
                              {"match_id": 1}) is None
    assert _tokens_of(_RECIPIENT) == {"recipient-phone"}


@pytest.mark.parametrize("breakage", ["post-raises", "send-all-raises",
                                      "pool-refuses"])
def test_a_push_that_blows_up_never_costs_the_message(fcm, monkeypatch,
                                                      breakage):
    _account(_SENDER)
    _account(_RECIPIENT)
    _phone(_RECIPIENT, "recipient-phone")
    if breakage == "post-raises":
        fcm.replies["recipient-phone"] = ConnectionError("connection reset")
    elif breakage == "send-all-raises":
        def _explode(*a, **kw):
            raise RuntimeError("bug in the FCM client")
        monkeypatch.setattr(main.push_service, "send_all", _explode)
    else:
        monkeypatch.setattr(main, "_PUSH_POOL", _RefusingPool())
    match_id = _match(_SENDER, _RECIPIENT)
    text = f"still delivered despite {breakage}"

    r = _send_message(match_id, text=text)
    assert r.status_code == 200, r.text
    assert r.json()["mine"] is True and r.json()["text"] == text

    db = main.SessionLocal()
    try:
        assert db.query(main.ConnectMessage).filter(
            main.ConnectMessage.match_id == match_id,
            main.ConnectMessage.text == text).count() == 1
        # The bell row was committed before the push was attempted.
        assert db.query(main.ConnectNotification).filter(
            main.ConnectNotification.user_email == _RECIPIENT,
            main.ConnectNotification.payload.contains(text)).count() == 1
    finally:
        db.close()
    # A failure is not a verdict on the phone.
    assert _tokens_of(_RECIPIENT) == {"recipient-phone"}


# _load_push_sender: the credential. Never a real one.

_FCM_ENV = "GOYO_FCM_SERVICE_ACCOUNT_B64"


def _b64(text: str) -> str:
    return base64.b64encode(text.encode()).decode()


@pytest.mark.parametrize("unset", [None, "", "   "],
                         ids=["absent", "empty", "blank"])
def test_no_credential_turns_push_off_with_one_warning(monkeypatch, caplog,
                                                       unset):
    if unset is None:
        monkeypatch.delenv(_FCM_ENV, raising=False)
    else:
        monkeypatch.setenv(_FCM_ENV, unset)
    with caplog.at_level(logging.WARNING, logger="goyo"):
        assert main._load_push_sender() is None
    [record] = [r for r in caplog.records if "[push]" in r.getMessage()]
    assert record.levelno == logging.WARNING
    assert "phone notifications are off" in record.getMessage()


_FAKE_KEY_BODY = "c2VjcmV0LWtleS1ieXRlcw=="     # base64 of "secret-key-bytes"


@pytest.mark.parametrize("value", [
    "definitely not base64 !!",
    _b64("not json at all"),
    _b64("[1, 2, 3]"),
    _b64(json.dumps({"type": "service_account", "project_id": "goyo-test"})),
    _b64(json.dumps({
        "type": "service_account", "project_id": "goyo-test",
        "client_email": "push@goyo-test.iam.gserviceaccount.com",
        "token_uri": "https://oauth2.googleapis.com/token",
        "private_key": ("-----BEGIN PRIVATE KEY-----\n" + _FAKE_KEY_BODY
                        + "\n-----END PRIVATE KEY-----\n"),
    })),
], ids=["not-base64", "not-json", "not-an-object", "missing-fields",
        "bad-private-key"])
def test_an_unusable_credential_is_an_error_and_push_stays_off(monkeypatch,
                                                               caplog, value):
    monkeypatch.setenv(_FCM_ENV, value)
    with caplog.at_level(logging.WARNING, logger="goyo"):
        assert main._load_push_sender() is None
    assert [r for r in caplog.records
            if r.levelno == logging.ERROR and "[push]" in r.getMessage()]
    # The log names the problem, never the secret.
    assert value not in caplog.text
    assert _FAKE_KEY_BODY not in caplog.text


def test_a_service_account_builds_a_sender_that_speaks_fcm(monkeypatch):
    """The happy path, with a key generated here and thrown away. Google is
    replaced at AuthorizedSession, so this checks what the sender asks for --
    the one narrow scope, a timeout -- and what it hands send_all back."""
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import rsa

    pem = rsa.generate_private_key(public_exponent=65537, key_size=2048) \
        .private_bytes(serialization.Encoding.PEM,
                       serialization.PrivateFormat.PKCS8,
                       serialization.NoEncryption()).decode()

    class _Response:
        def __init__(self, status, body):
            self.status_code, self._body = status, body

        def json(self):
            if isinstance(self._body, Exception):
                raise self._body
            return self._body

    sessions, calls = [], []
    replies = [_Response(200, {"name": "projects/goyo-test/messages/9"}),
               _Response(502, ValueError("<html>Bad Gateway</html>"))]

    class _Session:
        def __init__(self, credentials):
            self.credentials = credentials
            sessions.append(self)

        def post(self, url, json=None, timeout=None):
            calls.append((url, json, timeout))
            return replies.pop(0)

    monkeypatch.setattr(main, "AuthorizedSession", _Session)
    monkeypatch.setenv(_FCM_ENV, _b64(json.dumps({
        "type": "service_account", "project_id": "goyo-test",
        "private_key_id": "throwaway", "private_key": pem,
        "client_email": "push@goyo-test.iam.gserviceaccount.com",
        "client_id": "1", "token_uri": "https://oauth2.googleapis.com/token",
    })))

    project_id, post = main._load_push_sender()

    assert project_id == "goyo-test"
    [session] = sessions
    assert session.credentials.scopes == [push_service.FCM_SCOPE]
    assert session.credentials.service_account_email == \
        "push@goyo-test.iam.gserviceaccount.com"

    url = "https://fcm.googleapis.com/v1/projects/goyo-test/messages:send"
    assert post(url, {"message": {"token": "t"}}) == \
        (200, {"name": "projects/goyo-test/messages/9"})
    # A reply that is not JSON (a proxy's error page) is a status and None.
    assert post(url, {"message": {"token": "u"}}) == (502, None)
    assert calls[0] == (url, {"message": {"token": "t"}}, 10)


# ── Revocation: a registration dies with the session and the account ─────────
#
# Every way an account's sessions are revoked -- logout, a password change,
# suspension, deletion -- goes through _bump_token_version, and that now takes
# every phone the account registered. The purge takes whatever is left.
#
# Revoking bumps the account's token version, and _auth mints version-0
# tokens, so these tests use addresses of their own: a bump on _ALICE would
# turn every later _auth(_ALICE) in the file into a 401.

_REVOKED = "push_revoke_a@test.com"
_BYSTANDER = "push_revoke_b@test.com"


def _never_revoked(email):
    """`email` as _account makes it, with its sessions never revoked: token
    version 0 in the table and nothing cached. _current_token_version
    remembers a version for _TV_TTL_S, so without the pop a bump from an
    earlier test would still be in force."""
    _account(email)
    db = main.SessionLocal()
    try:
        user = db.query(main.User).filter(main.User.email == email).one()
        user.token_version = 0
        db.commit()
    finally:
        db.close()
    main._TOKEN_VERSIONS.pop(email, None)


def _listed_user_id(email) -> int:
    """The id the admin routes address `email` by. `joined` is filled in
    because those routes answer with UserSchema, which requires it."""
    db = main.SessionLocal()
    try:
        user = db.query(main.User).filter(main.User.email == email).one()
        user.joined = user.joined or "2026-01-01"
        db.commit()
        return user.id
    finally:
        db.close()


def test_logout_takes_the_callers_phones_and_leaves_everyone_elses(devices):
    """A dead session must not keep a lock screen. Logout signs the account
    out everywhere (see logout), so every one of its phones goes, not just
    the one that asked."""
    _never_revoked(_REVOKED)
    _never_revoked(_BYSTANDER)
    assert _register(_REVOKED).status_code == 200
    assert _register(_REVOKED, token="revoked-tablet").status_code == 200
    assert _register(_BYSTANDER, token="bystander-phone").status_code == 200

    r = client.post("/api/auth/logout", headers=_auth(_REVOKED))
    assert r.status_code == 200, r.text

    assert _tokens_of(_REVOKED) == set()
    assert _tokens_of(_BYSTANDER) == {"bystander-phone"}
    # And the revoked session cannot put one back.
    assert _register(_REVOKED).status_code == 401
    assert _tokens_of(_REVOKED) == set()


def test_suspending_an_account_takes_its_phones(devices):
    """Suspension revokes the account's sessions, so its phones go with them.
    The address is mixed-case on purpose: the admin route finds the account
    by id, push_devices is lower-cased, and an older users row may not be."""
    suspended = "Push_Revoke_Suspended@Test.com"
    _account(suspended)
    _account(_BYSTANDER)
    _phone(suspended, "suspended-phone")
    _phone(_BYSTANDER, "bystander-phone")

    r = client.put(f"/api/admin/users/{_listed_user_id(suspended)}/status",
                   json={"status": "Suspended"}, headers=_admin())
    assert r.status_code == 200, r.text
    assert r.json()["status"] == "Suspended"

    assert _tokens_of(suspended) == set()
    assert _tokens_of(_BYSTANDER) == {"bystander-phone"}


def test_the_purge_takes_any_phone_still_registered(devices):
    """Deleting the account already revoked its sessions, so there is
    normally nothing left by the time the purge runs -- but the purge is the
    promise that nothing personal survives, and it does not lean on that."""
    purged = "push_purged@test.com"
    _account(purged)
    _account(_BYSTANDER)
    _phone(purged, "purged-phone")
    _phone(purged, "purged-tablet")
    _phone(_BYSTANDER, "bystander-phone")

    db = main.SessionLocal()
    try:
        counts = main.purge_personal_data(db, purged, main._account_id(db, purged))
    finally:
        db.close()

    assert counts["push_devices"] == 2
    assert _tokens_of(purged) == set()
    assert _tokens_of(_BYSTANDER) == {"bystander-phone"}
