"""A session check that cannot be made refuses, with a 503 the app retries.

_current_token_version answered -1 when its database read failed and nothing
was cached, and decode_session_token then skipped the version comparison. So
during a database blip a revoked but unexpired token -- a signed-out phone, a
suspended account, a password changed against whoever stole it -- was let
through on every protected route, the admin API, refresh and the Connect
socket.

What must hold now, with the token-version read forced to raise:
- a token nothing vouches for gets 503 + Retry-After (never 200, never 401:
  a 401 would sign the phone out over a blip);
- a version cached inside _TV_TTL_S still vouches, so a live session keeps
  working through a blip as it always has;
- a mismatched version or a missing account is 401, database up or not;
- the Connect socket stops delivering (it is unregistered, not closed) until
  a later re-check vouches for it again, and a token found revoked once the
  database is back is closed 1008.

Same DB hazard as test_auth_hardening.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import json
import os
import sys
import threading
import time

import pytest
from sqlalchemy.exc import OperationalError

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_session_fail_closed.db")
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

TRAVELLER = "failclosed_traveller@example.com"
ADMIN = "failclosed_admin@example.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _wipe():
    db = main.SessionLocal()
    try:
        db.query(main.User).filter(
            main.User.email.in_([TRAVELLER, ADMIN])).delete(
                synchronize_session=False)
        db.commit()
    finally:
        db.close()
    main._TOKEN_VERSIONS.clear()
    main._connect_ws._sockets.clear()


@pytest.fixture(autouse=True)
def _accounts():
    _wipe()
    main.AccessGuardMiddleware._auth_hits.clear()
    db = main.SessionLocal()
    try:
        for email, role in ((TRAVELLER, "User"), (ADMIN, "Admin")):
            db.add(main.User(user_name=email.split("@")[0], email=email,
                             password="x", role=role, status="Active",
                             joined="2026-01-01", token_version=1))
        db.commit()
    finally:
        db.close()
    yield
    _wipe()          # the CI run shares one database across files
    main.AccessGuardMiddleware._auth_hits.clear()


def _db_down(monkeypatch):
    """The token-version read fails as it does when the pooler drops us."""
    def _boom(email):
        raise OperationalError("SELECT token_version", {}, Exception("down"))
    monkeypatch.setattr(main, "_read_token_version", _boom)


def _warm(email, version=1):
    # The cache's shape since #99: (version, cached_at, user_id, email_since).
    # Routes take the account from that cached id.
    db = main.SessionLocal()
    try:
        u = db.query(main.User).filter(main.User.email == email).first()
        main._TOKEN_VERSIONS[email] = (version, time.time(),
                                       u.id if u else None,
                                       u.email_since if u else None)
    finally:
        db.close()


def _bearer(token):
    return {"Authorization": f"Bearer {token}"}


def _live(email=TRAVELLER, amr=None):
    return main.create_session_token(email, 1, amr=amr)


def _revoked(email=TRAVELLER, amr=None):
    return main.create_session_token(email, 0, amr=amr)


def _assert_unavailable(res):
    assert res.status_code == 503, res.text
    assert res.json().get("detail")
    assert int(res.headers["Retry-After"]) > 0


# ── HTTP: the guarded app routes ────────────────────────────────────────────

def test_revoked_token_with_the_database_down_and_nothing_cached_is_503(monkeypatch):
    _db_down(monkeypatch)
    res = client.get(f"/api/app/user/{TRAVELLER}", headers=_bearer(_revoked()))
    _assert_unavailable(res)


def test_live_token_with_the_database_down_and_nothing_cached_is_503_not_401(monkeypatch):
    """Unknown is not refused: a 401 here would sign a live phone out."""
    _db_down(monkeypatch)
    res = client.get(f"/api/app/user/{TRAVELLER}", headers=_bearer(_live()))
    _assert_unavailable(res)


def test_a_fresh_cached_version_still_vouches_while_the_database_is_down(monkeypatch):
    _warm(TRAVELLER)
    _db_down(monkeypatch)
    res = client.get(f"/api/app/user/{TRAVELLER}", headers=_bearer(_live()))
    assert res.status_code == 200, res.text


def test_a_fresh_cached_version_still_refuses_a_revoked_token(monkeypatch):
    _warm(TRAVELLER)
    _db_down(monkeypatch)
    res = client.get(f"/api/app/user/{TRAVELLER}", headers=_bearer(_revoked()))
    assert res.status_code == 401


def test_an_expired_cache_entry_does_not_vouch_when_the_database_is_down(monkeypatch):
    main._TOKEN_VERSIONS[TRAVELLER] = (1, time.time() - main._TV_TTL_S - 1)
    _db_down(monkeypatch)
    res = client.get(f"/api/app/user/{TRAVELLER}", headers=_bearer(_live()))
    _assert_unavailable(res)


def test_a_mismatched_version_is_401_with_the_database_up():
    res = client.get(f"/api/app/user/{TRAVELLER}", headers=_bearer(_revoked()))
    assert res.status_code == 401


def test_a_token_for_an_account_with_no_row_is_401():
    ghost = "failclosed_ghost@example.com"
    res = client.get(f"/api/app/user/{ghost}",
                     headers=_bearer(main.create_session_token(ghost, 0)))
    assert res.status_code == 401


def test_a_bearer_only_route_outside_the_guard_is_503_too(monkeypatch):
    """push/register reads the token itself (bearer_email), not through
    OwnershipGuard: the 503 must come from the decode, not one middleware."""
    _db_down(monkeypatch)
    res = client.post("/api/app/push/register", headers=_bearer(_revoked()),
                      json={"token": "fcm-token", "platform": "android"})
    _assert_unavailable(res)


# ── Admin and refresh ───────────────────────────────────────────────────────

def test_admin_request_with_the_database_down_and_nothing_cached_is_503(monkeypatch):
    _db_down(monkeypatch)
    res = client.get("/api/admin/users",
                     headers=_bearer(_revoked(ADMIN, amr="otp")))
    _assert_unavailable(res)


def test_admin_request_with_a_mismatched_version_is_401():
    res = client.get("/api/admin/users",
                     headers=_bearer(_revoked(ADMIN, amr="otp")))
    assert res.status_code == 401


def test_admin_request_with_a_fresh_cached_version_works_while_the_lookup_is_down(monkeypatch):
    _warm(ADMIN)
    _db_down(monkeypatch)
    res = client.get("/api/admin/users",
                     headers=_bearer(_live(ADMIN, amr="otp")))
    assert res.status_code == 200, res.text


def test_refresh_with_the_database_down_and_nothing_cached_is_503(monkeypatch):
    _db_down(monkeypatch)
    res = client.post("/api/auth/refresh", headers=_bearer(_revoked()))
    _assert_unavailable(res)


def test_refresh_with_a_mismatched_version_is_401():
    res = client.post("/api/auth/refresh", headers=_bearer(_revoked()))
    assert res.status_code == 401


class _DownSession:
    """A session whose every query fails, as the pooler does when it drops us."""
    def query(self, *a, **k):
        raise OperationalError("SELECT users", {}, Exception("down"))

    def close(self):
        pass


def test_admin_guard_own_user_read_failing_is_503_not_500(monkeypatch):
    _warm(ADMIN)            # the version check passes from the cache ...
    monkeypatch.setattr(main, "SessionLocal", _DownSession)   # ... the role read fails
    res = client.get("/api/admin/users",
                     headers=_bearer(_live(ADMIN, amr="otp")))
    _assert_unavailable(res)


def test_refresh_own_row_read_failing_is_503_not_500():
    _warm(TRAVELLER)

    def _down_db():
        yield _DownSession()
    main.app.dependency_overrides[main.get_db] = _down_db
    try:
        res = client.post("/api/auth/refresh", headers=_bearer(_live()))
    finally:
        main.app.dependency_overrides.pop(main.get_db, None)
    _assert_unavailable(res)


# ── The Connect socket ──────────────────────────────────────────────────────

def _close_code_within(ws, seconds, heard=None):
    outcome = {}
    heard = [] if heard is None else heard

    def _wait():
        try:
            while True:
                heard.append(json.loads(ws.receive_text()))
        except WebSocketDisconnect as closed:
            outcome["code"] = closed.code

    waiter = threading.Thread(target=_wait, daemon=True)
    waiter.start()
    waiter.join(seconds)
    return outcome.get("code")


def _until(predicate, seconds=3.0):
    deadline = time.time() + seconds
    while time.time() < deadline:
        if predicate():
            return True
        time.sleep(0.02)
    return predicate()


def test_socket_first_frame_with_the_database_down_waits_unregistered(monkeypatch):
    """Nothing is delivered to a token nobody could check, and the socket is
    not closed either: the app resets its backoff once a socket opens, so a
    close would bring every phone back every 5 s for the whole outage."""
    monkeypatch.setattr(main, "WS_RECHECK_S", 0.1, raising=False)
    _db_down(monkeypatch)
    with client.websocket_connect(f"/ws/connect/{TRAVELLER}") as ws:
        ws.send_text(json.dumps({"token": _live()}))
        assert _close_code_within(ws, 0.5) is None
        assert TRAVELLER not in main._connect_ws.online_emails
        monkeypatch.undo()                       # the database is back
        monkeypatch.setattr(main, "WS_RECHECK_S", 0.1, raising=False)
        assert _until(lambda: TRAVELLER in main._connect_ws.online_emails),             "a socket was not resumed once its session could be checked"


def test_socket_first_frame_revoked_once_the_database_is_back_is_closed(monkeypatch):
    monkeypatch.setattr(main, "WS_RECHECK_S", 0.1, raising=False)
    _db_down(monkeypatch)
    with client.websocket_connect(f"/ws/connect/{TRAVELLER}") as ws:
        ws.send_text(json.dumps({"token": _revoked()}))
        time.sleep(0.3)       # a few re-checks; one waiter per socket, so no read here
        assert TRAVELLER not in main._connect_ws.online_emails
        monkeypatch.undo()
        monkeypatch.setattr(main, "WS_RECHECK_S", 0.1, raising=False)
        assert _close_code_within(ws, 5) == 1008
    assert TRAVELLER not in main._connect_ws.online_emails


def test_socket_recheck_pauses_delivery_when_the_session_cannot_be_checked(monkeypatch):
    monkeypatch.setattr(main, "WS_RECHECK_S", 0.1, raising=False)
    with client.websocket_connect(f"/ws/connect/{TRAVELLER}") as ws:
        ws.send_text(json.dumps({"token": _live()}))
        assert _until(lambda: TRAVELLER in main._connect_ws.online_emails)
        main._TOKEN_VERSIONS.clear()
        _db_down(monkeypatch)
        assert _until(lambda: TRAVELLER not in main._connect_ws.online_emails),             "a socket kept delivering to a token nobody could check"
        heard = []
        assert _close_code_within(ws, 0.3, heard) is None
        monkeypatch.undo()
        monkeypatch.setattr(main, "WS_RECHECK_S", 0.1, raising=False)
        assert _until(lambda: TRAVELLER in main._connect_ws.online_emails)
        assert len(main._connect_ws._sockets[TRAVELLER]) == 1   # once, not twice
        # Told each time: what was sent in between never reached it.
        assert _until(lambda: heard == [{"type": "ready"}] * 2), heard


def test_socket_revoked_during_the_outage_is_closed_once_it_can_be_checked(monkeypatch):
    monkeypatch.setattr(main, "WS_RECHECK_S", 0.1, raising=False)
    with client.websocket_connect(f"/ws/connect/{TRAVELLER}") as ws:
        ws.send_text(json.dumps({"token": _live()}))
        assert _until(lambda: TRAVELLER in main._connect_ws.online_emails)
        main._TOKEN_VERSIONS.clear()
        _db_down(monkeypatch)
        assert _until(lambda: TRAVELLER not in main._connect_ws.online_emails)
        db = main.SessionLocal()
        try:
            db.query(main.User).filter(main.User.email == TRAVELLER).update(
                {"token_version": 2})
            db.commit()
        finally:
            db.close()
        monkeypatch.undo()
        monkeypatch.setattr(main, "WS_RECHECK_S", 0.1, raising=False)
        assert _close_code_within(ws, 5) == 1008
    assert TRAVELLER not in main._connect_ws.online_emails


def test_socket_recheck_with_a_fresh_cached_version_stays_open(monkeypatch):
    monkeypatch.setattr(main, "WS_RECHECK_S", 0.1, raising=False)
    _warm(TRAVELLER)
    with client.websocket_connect(f"/ws/connect/{TRAVELLER}") as ws:
        ws.send_text(json.dumps({"token": _live()}))
        assert _until(lambda: TRAVELLER in main._connect_ws.online_emails)
        _db_down(monkeypatch)
        _warm(TRAVELLER)
        assert _close_code_within(ws, 0.5) is None
        assert TRAVELLER in main._connect_ws.online_emails
