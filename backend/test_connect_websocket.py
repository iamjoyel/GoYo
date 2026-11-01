"""The live push socket accepts its owner and turns everyone else away.

Written for the Starlette upgrade of audit finding 6. /ws/connect/{email} is the one route
no other test reaches, it runs through every layer of the middleware stack (BaseHTTPMiddleware
lets a websocket by; RequestBodyGuard and GZip are pure ASGI), and the upgrade moved those
layers three minor versions. The route authenticates by a first frame, never a query string.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import json
import os
import sys
import time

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
        ws.send_text("ping")      # keep-alive frames are accepted and ignored
        ws.send_text("ping")
        assert OWNER in main._connect_ws.online_emails
    assert _until(lambda: OWNER not in main._connect_ws.online_emails)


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
