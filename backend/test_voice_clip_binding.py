"""A voice clip belongs to one chat and to one message.

Security audit 2026-10-31, finding 21. connect_voice_upload filed a clip under a bare uuid and
connect_chat_send checked only the *shape* of the reference, so a member could attach a clip
that already belonged to another message to a message of their own, then retract theirs.
Retracting deletes the object, so the original message lost its recording: the other person in
the chat could destroy a voice note you had sent them, or a clip from a chat they had left.

The clip's name now carries the chat it was recorded for, and a clip can be attached to one
message only. Clips uploaded before this change have no chat in their name; they still send,
once, so a recording that was in flight at deploy time is not lost.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import re
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_voice_clip_binding.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

A = "a@example.com"
B = "b@example.com"
C = "c@example.com"

# A key in the shape connect_voice_upload produced before clips were named for their chat.
LEGACY_KEY = "/uploads/voice/2f1c9e6a-73b4-4d5e-9a01-8c7d6e5f4a3b.bin"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _wipe():
    db = main.SessionLocal()
    for name in ("ConnectMessage", "ConnectNotification", "ConnectMatch",
                 "ConnectBlock", "User"):
        db.query(getattr(main, name)).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()


@pytest.fixture(autouse=True)
def _clean(tmp_path, monkeypatch):
    # The upload route writes under ./uploads when no bucket is configured.
    monkeypatch.chdir(tmp_path)
    _wipe()
    yield
    _wipe()          # the CI run shares one database across files: leave no rows behind


def _chats():
    """A is in two chats (with B, and with C). Returns the two match ids."""
    db = main.SessionLocal()
    try:
        for email in (A, B, C):
            db.add(main.User(user_name=email.split("@")[0], email=email, password="x",
                             role="User", status="Active", joined="2026-01-01"))
        db.add(main.ConnectMatch(user_a=A, user_b=B, created_at=main._now_str()))
        db.add(main.ConnectMatch(user_a=A, user_b=C, created_at=main._now_str()))
        db.commit()
        ab, ac = [m.id for m in db.query(main.ConnectMatch)
                  .order_by(main.ConnectMatch.id).all()]
    finally:
        db.close()
    return ab, ac


def _as(email):
    return {"Authorization": f"Bearer {main.create_session_token(email)}"}


def _upload(email, match_id):
    # Ciphertext in all but name: a leading byte no audio container starts with.
    body = b"\x91" + os.urandom(2047)
    return client.post("/api/connect/voice", headers=_as(email),
                       data={"sender_email": email, "match_id": str(match_id)},
                       files={"file": ("clip.bin", body, "application/octet-stream")})


def _send(email, match_id, key):
    return client.post(f"/api/connect/chat/{match_id}/messages", headers=_as(email),
                       json={"sender_email": email, "text": "", "encrypted": False,
                             "audio_url": key, "audio_secs": 3})


def _retract(email, match_id, message_id):
    return client.delete(f"/api/connect/chat/{match_id}/messages/{message_id}",
                         params={"email": email}, headers=_as(email))


def _stored(key):
    return os.path.exists(os.path.join("uploads", key[len("/uploads/"):]))


def _message_count():
    db = main.SessionLocal()
    try:
        return db.query(main.ConnectMessage).count()
    finally:
        db.close()


def test_an_uploaded_clip_is_named_for_the_chat_it_was_recorded_for():
    ab, _ = _chats()
    uploaded = _upload(A, ab)
    assert uploaded.status_code == 200, uploaded.text
    key = uploaded.json()["audio_url"]
    found = re.fullmatch(r"/uploads/voice/(\d+)-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\.bin", key)
    assert found, "the key should carry the chat it was recorded for"
    assert int(found.group(1)) == ab
    assert _stored(key)


def test_a_clip_cannot_be_attached_to_a_chat_it_was_not_recorded_for():
    ab, ac = _chats()
    key = _upload(A, ab).json()["audio_url"]
    refused = _send(A, ac, key)
    assert refused.status_code == 400, refused.text
    assert _message_count() == 0


def test_a_clip_can_be_attached_to_one_message_only():
    ab, _ = _chats()
    key = _upload(A, ab).json()["audio_url"]
    assert _send(A, ab, key).status_code == 200
    again = _send(A, ab, key)
    assert again.status_code == 400, again.text
    assert _message_count() == 1


def test_the_other_member_cannot_retract_your_recording_by_attaching_it_again():
    ab, _ = _chats()
    key = _upload(A, ab).json()["audio_url"]
    assert _send(A, ab, key).status_code == 200
    # B reads the key off A's message, attaches it to a message of their own, then retracts
    # that message. Retracting deletes the object the first message still plays.
    grab = _send(B, ab, key)
    if grab.status_code == 200:
        _retract(B, ab, grab.json()["id"])
    assert _stored(key), "a recording one person sent must survive the other's retractions"


def test_a_refused_attach_names_nothing_about_where_the_clip_is():
    ab, ac = _chats()
    key = _upload(A, ab).json()["audio_url"]
    assert _send(A, ab, key).status_code == 200
    elsewhere = _send(A, ac, key)       # recorded for the other chat
    reused = _send(A, ab, key)          # right chat, already attached
    garbage = _send(A, ab, "/uploads/voice/not-a-clip.bin")
    assert elsewhere.status_code == reused.status_code == garbage.status_code == 400
    assert elsewhere.json() == reused.json() == garbage.json()


def test_a_clip_uploaded_before_this_change_still_sends_once():
    ab, ac = _chats()
    # In flight at deploy time: uploaded under the old name, not yet attached to anything.
    assert _send(A, ab, LEGACY_KEY).status_code == 200
    assert _send(B, ab, LEGACY_KEY).status_code == 400
    assert _send(A, ac, LEGACY_KEY).status_code == 400
    assert _message_count() == 1


def test_retracting_your_own_voice_note_still_removes_the_recording():
    ab, _ = _chats()
    key = _upload(A, ab).json()["audio_url"]
    sent = _send(A, ab, key)
    assert sent.status_code == 200
    assert _retract(A, ab, sent.json()["id"]).status_code == 200
    assert not _stored(key), "retracting a recording must still take it out of storage"
