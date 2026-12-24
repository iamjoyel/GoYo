"""Phone notifications: what a push says, and what FCM's answer means.

The backend already writes a notification row for five things -- a match, a
chat message, an intro, a notice from the GoYo team, and a place that was not
approved -- and tells any open WebSocket. That reaches nobody whose app is
closed, which on Android is almost everybody. This module turns one of those
five into a Firebase Cloud Messaging (HTTP v1) message and reads FCM's reply.

What a push is allowed to say is the decision everything else follows from:

    A push says THAT something happened, never WHO or WHAT.

A push is handed to Google to deliver and sits on a lock screen anyone can
read, and Connect chats are encrypted on the device -- putting a message preview
in a push would quietly undo that for every chat. So the Connect kinds
use fixed wording: no traveller's name, no email, no message or intro text.
That is structural, not careful: their copy is a literal in `_CONNECT_COPY`,
the payload is never read for text, and the only thing taken from it is a
match id, or a group's ref, that has to look like one, and whether a message
carries a trip. The tap opens the app,
where the real content is behind the session. Team notices and "place not approved" keep
their own wording, because that wording is either ours or the traveller's own
place name, and the notification is useless without it. A message from GoYo
Chat Support (kind "support") is titled with the name it was sent under, ours,
and says only that a message arrived: it may be about a report.

Pure module: no FastAPI, no SQLAlchemy, no Pydantic, and never `main`. The
network arrives as an injected `post(url, json) -> (status, body)`, so every
rule here -- the copy, the shape, which replies delete a token -- is testable
without an FCM project, a credential or the app. main.py owns the tokens, the
credentials and the thread the sends run on.
"""

from __future__ import annotations

import logging
import re
from typing import Callable

log = logging.getLogger("goyo.push")

# The one OAuth scope the service account needs. Deliberately not the broad
# cloud-platform scope: a leaked sender credential should be able to send a
# notification and nothing else.
FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging"

FCM_SEND_URL = "https://fcm.googleapis.com/v1/projects/{project_id}/messages:send"

# Android notification channels. The app creates both at startup; the ids are
# a contract with MainActivity.kt and must not change once shipped, because a
# channel's importance belongs to the user after creation and a renamed id
# would silently reset every choice they made in system settings.
CHANNEL_CONNECT, CHANNEL_UPDATES = "connect", "goyo_updates"

# A notice's full text lives in the bell. The push is a pointer to it, so it
# carries the headline and enough body to know whether to open the app now.
# The title cap matches what the admin endpoint already stores; the body cap
# is well under the 600 the bell keeps, and keeps any notice far inside FCM's
# 4 KB message limit, which otherwise rejects the whole push with a 400.
ADMIN_TITLE_MAX = 120
ADMIN_BODY_MAX = 240
# The bell's own fallback for an untitled notice (home_page.dart), so the shade
# and the bell never word the same notice two ways.
ADMIN_TITLE_FALLBACK = "A note from GoYo"

# Place names have no length limit where they are submitted, so the push sets
# one of its own -- same reason as the notice body.
PLACE_NAME_MAX = 100
PLACE_FALLBACK = "Your place"

_ELLIPSIS = "\u2026"

# GoYo Chat Support (case-support, 2026-12-06). The title is the sender name
# an admin chose (SupportIdentity), the body never says what the message is
# (owner's decision, 2026-12-06), and the tap opens the conversation by its
# ref: "general", or the random ref of a case conversation, never an id.
SUPPORT_TITLE_MAX = 60
SUPPORT_TITLE_FALLBACK = "GoYo Chat Support"
SUPPORT_BODY = "Sent you a message."
_SUPPORT_REF = re.compile(r"general|[A-Za-z0-9_-]{16,40}")

# (title, body) for the Connect kinds. Literals, and nothing from the payload
# is ever formatted into them -- see the module docstring. Adding a name here
# "just for matches" is exactly the change this table exists to prevent.
_CONNECT_COPY: dict[str, tuple[str, str]] = {
    "match": ("New connection", "You have a new connection on GoYo. Say hi!"),
    "message": ("New message", "You have a new message."),
    "intro": ("Someone said hi", "You have a new intro message."),
    "group_invite": ("Group invitation", "You have been invited to a group."),
    "group_message": ("New group message",
                      "You have a new message in a group."),
    # A like that is not a match yet.
    "connection_request": ("New connection request",
                           "Someone would like to connect with you."),
}
# A message that carries a shared trip, which its payload says with kind "trip".
# The line is all there is to say, so there is no body. The bell says the same.
TRIP_COPY = ("Someone shared a trip with you", "")

# The group kinds, each with what comes before the group's ref in its Android
# tag. The two differ, so that a message does not replace an invitation.
_GROUP_TAGS = {"group_invite": "group-invite-", "group_message": "group-"}
# What installed apps are told a group's push is, and that of a connection
# request: a type they know, and which opens the Chats list. `kind` tells newer
# ones more.
_GROUP_TYPE = "intro"
_GROUP_REF = re.compile(r"[A-Za-z0-9_-]{16,40}")

# Outcomes of one send. The caller deletes "unregistered" tokens and keeps
# everything else; see `classify` for why that split is drawn so tightly.
SENT, UNREGISTERED, FAILED = "sent", "unregistered", "failed"


def notification_copy(kind: str, payload: dict | None) -> tuple[str, str, str] | None:
    """(title, body, channel) for one notification, or None for a kind we do
    not know.

    None means nothing is sent. An unknown kind is a new notification type the
    backend learned before this table did; guessing wording for it would be
    inventing a sentence, and a silent miss is the lesser harm -- the bell
    still shows it.
    """
    if kind in _CONNECT_COPY:
        title, body = (TRIP_COPY if _is_trip(kind, payload)
                       else _CONNECT_COPY[kind])
        return title, body, CHANNEL_CONNECT
    payload = payload if isinstance(payload, dict) else {}
    if kind == "admin":
        title = _clip(_text(payload.get("title")), ADMIN_TITLE_MAX)
        body = _clip(_text(payload.get("body")), ADMIN_BODY_MAX)
        # A notice may legitimately have no body. An empty string is the same
        # as an absent field in FCM's proto3 JSON, so it is sent as-is rather
        # than branching the message shape.
        return title or ADMIN_TITLE_FALLBACK, body, CHANNEL_UPDATES
    if kind == "place_rejected":
        place = _clip(_text(payload.get("place_name")), PLACE_NAME_MAX)
        # Quoted when it is the traveller's own name for it, so a place called
        # "Old Harbour" does not read as part of the sentence. The fallback is
        # left unquoted -- quoting it would present our placeholder as if it
        # were a name they typed.
        subject = f'"{place}"' if place else PLACE_FALLBACK
        return ("Place not approved", f"{subject} wasn't added to the map.",
                CHANNEL_UPDATES)
    if kind == "support":
        title = _clip(_text(payload.get("title")), SUPPORT_TITLE_MAX)
        return title or SUPPORT_TITLE_FALLBACK, SUPPORT_BODY, CHANNEL_UPDATES
    return None


def build_message(token: str, kind: str, payload: dict | None) -> dict | None:
    """The FCM v1 request body for one token, or None when nothing is sent.

    The `data` block is what the app routes a tap from: `type` always, and
    `match_id` only when there is one, so a tap on a message opens that chat.
    FCM rejects the whole message with a 400 if any data value is not a
    string, so the id is sent as text and the app parses it back.

    Priority follows the channel. A chat is a conversation, so it goes HIGH
    to reach a phone in Doze promptly. A team notice or a moderation result
    can wait for the next maintenance window, and Android demotes apps that
    spend high priority on things that are not urgent.
    """
    copy = notification_copy(kind, payload)
    if copy is None:
        return None
    title, body, channel = copy
    payload = payload if isinstance(payload, dict) else {}

    data = {"type": kind}
    match_id = _match_id(payload)
    if match_id is not None:
        data["match_id"] = match_id

    android_notification = {"channel_id": channel}
    ref = _support_ref(payload) if kind == "support" else None
    if ref is not None:
        # The ref routes the tap, and the tag keeps one line in the shade per
        # conversation, as a chat does.
        data["ref"] = ref
        android_notification["tag"] = f"support-{ref}"
    if kind == "message" and match_id is not None:
        # Android replaces a notification that shares a tag, so a burst of
        # messages in one chat is one line in the shade that updates, not a
        # stack of identical "New message" rows. Per chat, not global: two
        # people writing at once are still two notifications.
        android_notification["tag"] = f"chat-{match_id}"
    if kind == "match" and _trip_ref(payload) is not None:
        # They asked to connect for a trip, which the tap then opens.
        data["trip_ref"] = _trip_ref(payload)
    if _is_trip(kind, payload):
        # Beside the type, which stays the one that installed apps open a chat
        # for.
        data["kind"] = "trip"

    if kind in _GROUP_TAGS:
        data = {"type": _GROUP_TYPE, "kind": kind}     # and no match id
        ref = _group_ref(payload)
        if ref is not None:
            data["ref"] = ref
            android_notification["tag"] = _GROUP_TAGS[kind] + ref
    if kind == "connection_request":
        # Nothing of its payload: whoever liked them is for the app to show.
        data = {"type": _GROUP_TYPE, "kind": kind}
        android_notification["tag"] = "connection-request"

    return {
        "message": {
            "token": token,
            "notification": {"title": title, "body": body},
            "data": data,
            "android": {
                "priority": "HIGH" if channel == CHANNEL_CONNECT else "NORMAL",
                "notification": android_notification,
            },
        }
    }


def classify(status: int | None, body: dict | None) -> str:
    """What one FCM reply means for the token: "sent", "unregistered" (the
    token is dead -- delete it) or "failed" (keep it; this send did not land).

    Deleting a token is permanent: that phone gets nothing until the app runs
    again and re-registers. So only the two replies that are about the TOKEN
    prune it:

    - 404 with errorCode UNREGISTERED: the app was uninstalled, or the token
      expired or was rotated. The errorCode is required, not just the
      NOT_FOUND status beside it -- NOT_FOUND is Google's generic "no such
      thing", and a wrong project id says it too, for every token at once.
    - 403 with errorCode SENDER_ID_MISMATCH: the token belongs to a different
      Firebase project, so it will never work for ours.

    Everything else keeps the token, including replies that look final:

    - 400 INVALID_ARGUMENT is also what FCM returns for a malformed MESSAGE.
      Pruning on it would delete every token in the table the first time we
      shipped a payload bug, and the fix would not bring a single one back.
      A token that really is garbage ages out under the retention policy.
    - A 403 without SENDER_ID_MISMATCH, and any 401, are about OUR credential
      (a revoked key, a lost IAM role) -- same blast radius as the 400.
    - A 404 with no FCM error body is also what a wrong URL returns. Without
      FCM saying the token is dead we cannot tell the two apart, and a guess
      that deletes is worse than one that retries.
    - 429, 5xx and None (timeout, no response) are transient.
    """
    if status == 200:
        return SENT
    error = body.get("error") if isinstance(body, dict) else None
    if not isinstance(error, dict):
        return FAILED
    codes = _fcm_error_codes(error)
    if status == 404 and "UNREGISTERED" in codes:
        return UNREGISTERED
    if status == 403 and "SENDER_ID_MISMATCH" in codes:
        return UNREGISTERED
    return FAILED


def send_all(project_id: str, tokens: list[str], kind: str, payload: dict | None,
             post: Callable[[str, dict], tuple]) -> dict[str, str]:
    """Send one notification to each token. Returns {token: outcome}.

    One request per token, in turn. FCM v1 has no multicast, and at tester
    scale a person has one or two phones, so batching would be machinery for
    a problem we do not have. Each send is isolated: a timeout or a raised
    exception on one phone is that phone's "failed", never the end of the
    loop -- one flaky device must not cost everyone else their notification.

    An unknown kind posts nothing and returns {} (nothing was attempted).
    A token listed twice is pushed once, so a duplicate row never buzzes the
    same phone twice.
    """
    if notification_copy(kind, payload) is None:
        return {}
    url = FCM_SEND_URL.format(project_id=project_id)
    outcomes: dict[str, str] = {}
    unique = dict.fromkeys(t for t in (tokens or []) if isinstance(t, str) and t)
    for token in unique:
        message = build_message(token, kind, payload)
        try:
            status, body = post(url, message)
        except Exception as exc:  # noqa: BLE001 -- one phone never stops the rest
            # The outcome says "failed"; only the log can say why. The token
            # itself is kept out of the log -- it is an address for a phone.
            log.warning("[push] %s send raised %s: %s", kind,
                        type(exc).__name__, str(exc)[:200])
            outcomes[token] = FAILED
            continue
        outcome = classify(status, body)
        if outcome == FAILED:
            # A 400 here is most likely our payload, not the phone -- this
            # line is where a shipped message bug would first show up.
            log.warning("[push] %s not delivered: HTTP %s %s", kind, status,
                        _error_summary(body))
        outcomes[token] = outcome
    return outcomes


# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------

def _text(value) -> str:
    return "" if value is None else str(value).strip()


def _clip(text: str, limit: int) -> str:
    """At most `limit` characters, ending in an ellipsis when cut, so a
    shortened notice reads as shortened rather than as a sentence that
    stops mid-word."""
    if len(text) <= limit:
        return text
    return text[:limit - 1].rstrip() + _ELLIPSIS


def _is_trip(kind: str, payload: dict | None) -> bool:
    """Whether this is a message that carries a shared trip. The one word is
    looked for, and nothing else under "kind" is ever passed on."""
    return (kind == "message" and isinstance(payload, dict)
            and payload.get("kind") == "trip")


def _match_id(payload: dict) -> str | None:
    """The match id as FCM data text, or None when there is not a usable one.

    Only an int, or a string of nothing but digits, counts. Anything else is
    dropped rather than passed on: the id lands in the data block AND the
    notification tag, so a caller that handed over a profile dict, or a string
    that merely sits under the "match_id" key, would otherwise ship a name, an
    email or a message inside a push that is meant to say none of them.
    """
    value = payload.get("match_id")
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return str(value)
    if isinstance(value, str) and value.isascii() and value.isdigit():
        return value
    return None


def _support_ref(payload: dict) -> str | None:
    """A conversation ref as FCM data text, or None. Only "general" or a
    random ref's shape passes, for the reason _match_id gives: it lands in
    the data block and the tag."""
    value = payload.get("ref")
    if isinstance(value, str) and value.isascii() and _SUPPORT_REF.fullmatch(value):
        return value
    return None


def _group_ref(payload: dict) -> str | None:
    """A group's ref as FCM data text, or None: _support_ref's rule."""
    value = payload.get("ref")
    if isinstance(value, str) and _GROUP_REF.fullmatch(value):
        return value
    return None


def _trip_ref(payload: dict) -> str | None:
    """A shared trip's ref as FCM data text, or None: _support_ref's rule."""
    value = payload.get("trip_ref")
    if isinstance(value, str) and _GROUP_REF.fullmatch(value):
        return value
    return None


def _fcm_error_codes(error: dict) -> set[str]:
    """Every FCM errorCode in an error's details. FCM puts the token-level
    verdict (UNREGISTERED, SENDER_ID_MISMATCH) here rather than in the HTTP
    status, and a malformed entry is skipped rather than trusted."""
    details = error.get("details")
    if not isinstance(details, list):
        return set()
    return {d["errorCode"] for d in details
            if isinstance(d, dict) and isinstance(d.get("errorCode"), str)}


def _error_summary(body) -> str:
    error = body.get("error") if isinstance(body, dict) else None
    if not isinstance(error, dict):
        return ""
    codes = ",".join(sorted(_fcm_error_codes(error)))
    return f"{error.get('status', '')} {codes} {str(error.get('message', ''))[:200]}".strip()
