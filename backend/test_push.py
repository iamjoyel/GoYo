"""Phone push notifications (`push_service.py`).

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

This section imports only `push_service`, so it runs without booting the app.
"""
import ast
import json
import os
import sys

import pytest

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
