"""The live push socket accepts its owner and turns everyone else away.

Written for the Starlette upgrade of audit finding 6. /ws/connect/{email} is the one route
no other test reaches, it runs through every layer of the middleware stack (BaseHTTPMiddleware
lets a websocket by; RequestBodyGuard and GZip are pure ASGI), and the upgrade moved those
layers three minor versions. The route authenticates by a first frame, never a query string.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import asyncio
import json
import os
import sys
import threading
import time

import jwt
import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_connect_websocket.db")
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
from starlette.websockets import WebSocketDisconnect  # noqa: E402

client = TestClient(main.app)

OWNER = "owner@example.com"
OTHER = "other@example.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _wipe():
    db = main.SessionLocal()
    db.query(main.User).delete()
    chats = [i for (i,) in db.query(main.ConnectMatch.id).filter(
        main.ConnectMatch.user_a == OWNER)]
    said = [i for (i,) in db.query(main.ConnectMessage.id).filter(
        main.ConnectMessage.match_id.in_(chats))]
    for column, values in ((main.MessageLike.message_id, said),
                           (main.ConnectMessage.id, said),
                           (main.ConnectBlock.blocker_email, [OWNER, OTHER]),
                           (main.ConnectMatch.id, chats)):
        db.query(column.class_).filter(column.in_(values)).delete(
            synchronize_session=False)
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()
    main._connect_ws._sockets.clear()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    for email in (OWNER, OTHER):
        db = main.SessionLocal()
        db.add(main.User(user_name=email.split("@")[0], email=email, password="x",
                         role="User", status="Active", joined="2026-01-01"))
        db.commit()
        db.close()
    yield
    _wipe()          # the CI run shares one database across files: leave no rows behind


def _first_frame(email):
    return json.dumps({"token": main.create_session_token(email)})


def _until(predicate, seconds=3.0):
    """The server side runs on another thread; give it a moment to catch up."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        if predicate():
            return True
        time.sleep(0.02)
    return predicate()


def test_the_owner_is_registered_and_the_socket_stays_open():
    with client.websocket_connect(f"/ws/connect/{OWNER}") as ws:
        ws.send_text(_first_frame(OWNER))
        assert _until(lambda: OWNER in main._connect_ws.online_emails)
        # Said once it is registered, so an app that reads again when it hears
        # this misses nothing that was sent while it was away.
        assert ws.receive_json() == {"type": "ready"}
        ws.send_text("ping")      # keep-alive frames are accepted and ignored
        ws.send_text("ping")
        assert OWNER in main._connect_ws.online_emails
    assert _until(lambda: OWNER not in main._connect_ws.online_emails)


def test_a_socket_that_ends_while_its_session_is_checked_is_let_go(monkeypatch):
    """The task can be cancelled there, which is no WebSocketDisconnect. Left
    behind, the phone would count as online until the server restarts."""
    checked, checking, let_go = [], threading.Event(), threading.Event()

    def check(token, email):
        checked.append(email)
        if len(checked) > 1:                    # the first is the sign-in
            checking.set()
            let_go.wait(5)
        return True

    monkeypatch.setattr(main, "_socket_session_live", check)

    class Phone:
        async def accept(self):
            pass

        async def receive_text(self):
            return _first_frame(OWNER)

        async def send_text(self, said):
            pass

    async def end_it():
        task = asyncio.create_task(main.connect_websocket(Phone(), OWNER))
        await asyncio.to_thread(checking.wait, 5)
        assert OWNER in main._connect_ws.online_emails
        task.cancel()
        let_go.set()
        with pytest.raises(asyncio.CancelledError):
            await task

    asyncio.run(end_it())
    assert OWNER not in main._connect_ws.online_emails


@pytest.mark.parametrize("cancelled", [False, True])
def test_a_phone_that_goes_while_it_is_told_it_is_ready_is_let_go(
        monkeypatch, cancelled):
    monkeypatch.setattr(main, "_socket_session_live", lambda token, email: True)

    class Phone:
        frames = [_first_frame(OWNER)]

        async def accept(self):
            pass

        async def receive_text(self):
            if self.frames:
                return self.frames.pop()
            raise WebSocketDisconnect(1006)

        async def send_text(self, said):
            assert OWNER in main._connect_ws.online_emails
            raise asyncio.CancelledError if cancelled else RuntimeError("gone")

    async def end_it():
        await main.connect_websocket(Phone(), OWNER)

    if cancelled:
        with pytest.raises(asyncio.CancelledError):
            asyncio.run(end_it())
    else:
        asyncio.run(end_it())
    assert OWNER not in main._connect_ws.online_emails


def test_a_bare_token_frame_is_tolerated():
    with client.websocket_connect(f"/ws/connect/{OWNER}") as ws:
        ws.send_text(main.create_session_token(OWNER))
        assert _until(lambda: OWNER in main._connect_ws.online_emails)


def test_a_token_that_is_not_one_is_closed_with_a_policy_violation():
    with client.websocket_connect(f"/ws/connect/{OWNER}") as ws:
        ws.send_text(json.dumps({"token": "not-a-token"}))
        with pytest.raises(WebSocketDisconnect) as closed:
            ws.receive_text()
    assert closed.value.code == 1008
    assert OWNER not in main._connect_ws.online_emails


def test_someone_elses_token_cannot_listen_on_your_channel():
    with client.websocket_connect(f"/ws/connect/{OWNER}") as ws:
        ws.send_text(_first_frame(OTHER))
        with pytest.raises(WebSocketDisconnect) as closed:
            ws.receive_text()
    assert closed.value.code == 1008
    assert main._connect_ws.online_emails == []


def test_a_crafted_host_header_changes_nothing_for_the_socket():
    with client.websocket_connect(f"/ws/connect/{OWNER}", headers={"Host": "x#"}) as ws:
        ws.send_text(_first_frame(OWNER))
        assert _until(lambda: OWNER in main._connect_ws.online_emails)


# Audit finding 19: the token was checked once, on the first frame, and a socket then stayed
# open however long it lived: past the token's expiry, after a sign-out or a suspension revoked
# the session, for as long as the phone kept pinging. The channel carries every chat message as
# it arrives, so a dead session must lose it. The socket now re-reads its token every
# WS_RECHECK_S, with the same decode every HTTP request gets.

def _close_code_within(ws, seconds):
    """The code the server closed the socket with, or None if it stayed open.

    Read on another thread so a server that never closes fails the test instead of hanging it."""
    outcome = {}

    def _wait():
        try:
            while True:
                ws.receive_text()
        except WebSocketDisconnect as closed:
            outcome["code"] = closed.code

    waiter = threading.Thread(target=_wait, daemon=True)
    waiter.start()
    waiter.join(seconds)
    return outcome.get("code")


def _revoke(email):
    db = main.SessionLocal()
    try:
        user = db.query(main.User).filter(main.User.email == email).one()
        user.token_version = int(user.token_version or 0) + 1
        db.commit()
    finally:
        db.close()
    main._TOKEN_VERSIONS.pop(email, None)


def test_a_socket_is_closed_when_its_session_is_revoked(monkeypatch):
    monkeypatch.setattr(main, "WS_RECHECK_S", 0.1, raising=False)
    with client.websocket_connect(f"/ws/connect/{OWNER}") as ws:
        ws.send_text(_first_frame(OWNER))
        assert _until(lambda: OWNER in main._connect_ws.online_emails)
        _revoke(OWNER)
        assert _close_code_within(ws, 5) == 1008, \
            "a revoked session kept its live channel open"
    assert _until(lambda: OWNER not in main._connect_ws.online_emails)


def test_a_socket_is_closed_when_its_token_expires(monkeypatch):
    monkeypatch.setattr(main, "WS_RECHECK_S", 0.1, raising=False)
    short = jwt.encode({"sub": OWNER, "tv": 0, "exp": int(time.time()) + 2},
                       main.JWT_SECRET_KEY, algorithm=main.JWT_ALGORITHM)
    with client.websocket_connect(f"/ws/connect/{OWNER}") as ws:
        ws.send_text(json.dumps({"token": short}))
        assert _until(lambda: OWNER in main._connect_ws.online_emails)
        assert _close_code_within(ws, 8) == 1008, \
            "a token past its expiry kept its live channel open"
    assert _until(lambda: OWNER not in main._connect_ws.online_emails)


def test_a_live_session_keeps_its_socket_across_the_rechecks(monkeypatch):
    monkeypatch.setattr(main, "WS_RECHECK_S", 0.1, raising=False)
    with client.websocket_connect(f"/ws/connect/{OWNER}") as ws:
        ws.send_text(_first_frame(OWNER))
        assert _until(lambda: OWNER in main._connect_ws.online_emails)
        assert _close_code_within(ws, 1) is None      # a second of rechecks, none refuses
        ws.send_text("ping")                          # and it still takes frames
        assert OWNER in main._connect_ws.online_emails


# A message in a one-to-one chat that changes. The other person's open apps are told
# which one, and read the chat again; until now they showed what it had been.

def _said(other=OTHER, by=OWNER):
    """(the chat of OWNER and `other`, the number of a message in it)"""
    with main.SessionLocal() as db:
        match = main.ConnectMatch(user_a=OWNER, user_b=other,
                                  created_at=main._now_str())
        db.add(match)
        db.flush()
        msg = main.ConnectMessage(match_id=match.id, sender_email=by, text="At six?",
                                  created_at=main._now_str(), encrypted=False)
        db.add(msg)
        db.commit()
        return match.id, msg.id


def _change(what, chat, said, person=OWNER, text="At seven?"):
    path = f"/api/connect/chat/{chat}/messages/{said}"
    headers = {"Authorization": f"Bearer {main.create_session_token(person)}"}
    if what == "edit":
        return client.patch(path, headers=headers,
                            json={"email": person, "text": text})
    if what == "delete":
        return client.delete(f"{path}?email={person}", headers=headers)
    return client.post(f"{path}/like", headers=headers, json={"email": person})


@pytest.fixture
def live(monkeypatch):
    """[(address, event)] sent to open apps."""
    sent = []
    monkeypatch.setattr(main._connect_ws, "push",
                        lambda who, event: sent.append((who, event)))
    return sent


@pytest.mark.parametrize("other", [OTHER, "Other.Person@Example.com"])
def test_an_open_app_hears_that_a_message_changed(other):
    if other != OTHER:
        with main.SessionLocal() as db:
            db.add(main.User(user_name="mixed", email=other, password="x",
                             role="User", status="Active", joined="2026-01-01"))
            db.commit()
    chat, said = _said(other)
    heard = []

    def listen():
        # On another thread, for the reason _close_code_within gives.
        try:
            while True:
                heard.append(json.loads(ws.receive_text()))
        except WebSocketDisconnect:
            pass

    with client.websocket_connect(f"/ws/connect/{other}") as ws:
        ws.send_text(_first_frame(other))
        assert ws.receive_json() == {"type": "ready"}
        threading.Thread(target=listen, daemon=True).start()
        for times, what in enumerate(("edit", "like", "like", "delete"), 1):
            answer = _change(what, chat, said)
            assert answer.status_code == 200, answer.text
            assert _until(lambda: len(heard) >= times), what
    # Nothing else in it: no words, no address, and not a `message`, which an app
    # already installed would count as unread.
    assert heard == [{"type": "message_changed", "match_id": chat,
                      "message_id": said}] * 4


@pytest.mark.parametrize("what", ["edit", "like", "delete"])
def test_only_the_other_person_hears_it_and_only_once_it_is_saved(monkeypatch, what):
    """Whoever did it is not told on their other phones, as with a message they
    send. No bell row and no push."""
    chat, said = _said()
    seen, pushes = [], []

    def push(who, event):
        with main.SessionLocal() as db:
            msg = db.query(main.ConnectMessage).filter_by(id=said).one()
            likes = db.query(main.MessageLike).filter_by(message_id=said).count()
            seen.append((who, event["type"], {
                "edit": msg.text == "At seven?", "like": likes == 1,
                "delete": bool(msg.deleted_at)}[what]))

    monkeypatch.setattr(main._connect_ws, "push", push)
    monkeypatch.setattr(main, "_push_to_devices", lambda *a: pushes.append(a))
    with main.SessionLocal() as db:
        bells = db.query(main.ConnectNotification).count()
    assert _change(what, chat, said).status_code == 200
    assert seen == [(OTHER, "message_changed", True)]
    with main.SessionLocal() as db:
        assert db.query(main.ConnectNotification).count() == bells
    assert pushes == []


def test_a_like_by_the_other_person_reaches_whoever_wrote_it(live):
    chat, said = _said()
    assert _change("like", chat, said, OTHER).json() == {"liked": True, "likes": 1}
    assert live == [(OWNER, {"type": "message_changed", "match_id": chat,
                             "message_id": said})]


def test_likes_have_a_limit_as_each_wakes_the_other_phone(live):
    main._RATE_STORES.pop("chat_like", None)
    chat, said = _said()
    codes = [_change("like", chat, said).status_code for _ in range(62)]
    assert codes == [200] * 60 + [429] * 2
    assert len(live) == 60
    # The other person has their own.
    assert _change("like", chat, said, OTHER).status_code == 200
    main._RATE_STORES.pop("chat_like", None)


def test_a_like_on_a_deleted_message_is_not_told(live):
    chat, said = _said()
    assert _change("delete", chat, said).status_code == 200
    live.clear()
    assert _change("like", chat, said).status_code == 200
    assert live == []


def test_nobody_hears_of_a_change_that_was_refused_or_changed_nothing(live):
    chat, said = _said()
    _, elsewhere = _said("third@example.com")
    for what, number, person in (("edit", said, OTHER), ("delete", said, OTHER),
                                 ("edit", elsewhere, OWNER), ("like", elsewhere, OTHER),
                                 ("delete", said + 1000, OWNER)):
        assert _change(what, chat, number, person).status_code in (403, 404)
    assert _change("edit", chat, said, text=" ").status_code == 400
    assert live == []
    # The first edit to the same words still marks the message as edited.
    for times in (1, 1):
        assert _change("edit", chat, said, text="At six?").status_code == 200
        assert len(live) == times
    assert _change("delete", chat, said).status_code == 200
    assert _change("delete", chat, said).status_code == 400
    assert len(live) == 2


@pytest.mark.parametrize("who, whom", [(OWNER, OTHER), (OTHER, OWNER)])
def test_nobody_hears_of_a_change_across_a_block(live, who, whom):
    chat, said = _said()
    with main.SessionLocal() as db:
        db.add(main.ConnectBlock(blocker_email=who, blocked_email=whom,
                                 created_at=main._now_str()))
        db.commit()
    for what in ("edit", "like", "delete"):
        for person in (OWNER, OTHER):
            assert _change(what, chat, said, person).status_code == 403
    assert live == []


def test_a_change_stands_though_nobody_could_be_told(monkeypatch, caplog):
    chat, said = _said()

    def fails(who, event):
        raise RuntimeError(who)

    monkeypatch.setattr(main._connect_ws, "push", fails)
    assert _change("edit", chat, said).json()["status"] == "ok"
    assert _change("like", chat, said).json() == {"liked": True, "likes": 1}
    assert _change("like", chat, said).json() == {"liked": False, "likes": 0}
    assert _change("delete", chat, said).json() == {"status": "ok"}
    assert caplog.text.count("change not told: RuntimeError") == 4
    assert OTHER not in caplog.text
