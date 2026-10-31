"""A session token can be renewed while it is still live, and only then.

Every token used to die exactly 30 days after sign-in, and nothing could renew
one. Between 7 and 9 October 2026 the three testers who joined on 7 September
found every account screen refusing them -- Home said "We couldn't reach GoYo"
-- and only reinstalling the app got them back in. The app now trades its token
for a fresh one once it is a week old, through POST /api/auth/refresh.

What must hold: a refresh never revives what is dead. Expired, revoked
(including a revocation this worker's 30 s version cache has not seen yet),
Suspended, unknown, a signup ticket or no token at all is 401, and the token a
refresh hands out dies with the next sign-out like any other.

Same DB hazard as test_auth_hardening.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys
import time

import jwt
import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_session_refresh.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
# Force local disk storage -- main.py calls load_dotenv(), and on a developer
# machine backend/.env holds real R2 keys. See test_app_security.py.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

_DAY = 86400


@pytest.fixture(autouse=True)
def _clear_limiters():
    """One IP for the whole suite, and /api/auth/* is capped at 15 a minute.
    Cleared after as well as before: the limiter is process-wide, and the next
    file's module fixtures run before its own reset (test_auth_hardening.py)."""
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()
    yield
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _register(email, password="refresh-pw"):
    # The public register route is gone (audit 2026-10-31, finding 2), so write
    # the row an admin-added account has.
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name=email.split("@")[0].replace("-", "_"),
                         email=email, password=main.get_password_hash(password),
                         role="User", status="Active", joined="2026-01-01"))
        db.commit()
    finally:
        db.close()


def _token(email, password="refresh-pw"):
    r = client.post("/api/auth/login",
                    json={"email": email, "password": password})
    assert r.status_code == 200, r.text
    return r.json()["token"]


def _auth(token):
    return {"Authorization": f"Bearer {token}"}


def _with_exp(token, exp):
    """The same session -- same account, same version -- ending at `exp`."""
    claims = jwt.decode(token, options={"verify_signature": False})
    return jwt.encode({"sub": claims["sub"], "tv": claims["tv"], "exp": exp},
                      main.JWT_SECRET_KEY, algorithm=main.JWT_ALGORITHM)


def _claims(token):
    return jwt.decode(token, options={"verify_signature": False})


def _row(email):
    db = main.SessionLocal()
    try:
        return db.query(main.User).filter(main.User.email == email).first()
    finally:
        db.close()


def _set(email, **fields):
    db = main.SessionLocal()
    try:
        user = db.query(main.User).filter(main.User.email == email).first()
        for k, v in fields.items():
            setattr(user, k, v)
        db.commit()
    finally:
        db.close()


def _refresh(token=None):
    return client.post("/api/auth/refresh",
                       headers=_auth(token) if token else {})


def test_a_live_token_is_traded_for_a_fresh_30_days():
    _register("refresh-live@example.com")
    # An hour left, so a renewed 30 days cannot pass as the same expiry.
    short = _with_exp(_token("refresh-live@example.com"),
                      int(time.time()) + 3600)

    r = _refresh(short)
    assert r.status_code == 200, r.text
    fresh = r.json().get("token")
    assert fresh, "a live session was not renewed"

    claims = _claims(fresh)
    assert claims["sub"] == "refresh-live@example.com"
    assert claims["tv"] == int(_row("refresh-live@example.com").token_version
                               or 0)
    assert claims["exp"] >= time.time() + 29.9 * _DAY, \
        "the renewed token must carry a fresh 30 days"
    assert client.get("/api/app/user/refresh-live@example.com",
                      headers=_auth(fresh)).status_code == 200


def test_an_expired_token_is_not_renewed():
    """The whole point of an expiry: a token past it is dead, and trading it
    in would make it immortal for anyone who ever lifted one."""
    _register("refresh-lapsed@example.com")
    dead = _with_exp(_token("refresh-lapsed@example.com"),
                     int(time.time()) - 3 * _DAY)

    r = _refresh(dead)
    assert r.status_code == 401, r.text
    assert r.json()["detail"] == "Please sign in again to continue"


def test_a_revoked_token_is_not_renewed_even_inside_the_version_cache():
    """bearer_email checks a per-worker cache up to 30 s behind. A token
    revoked on another worker still passes it here, and a refresh built on it
    would un-revoke it. The row decides -- the same rule as logout's
    re-issue."""
    _register("refresh-revoked@example.com")
    token = _token("refresh-revoked@example.com")
    # Warm this worker's cache with the version the token carries.
    assert client.get("/api/app/user/refresh-revoked@example.com",
                      headers=_auth(token)).status_code == 200

    row = _row("refresh-revoked@example.com")
    _set("refresh-revoked@example.com",
         token_version=int(row.token_version or 0) + 1)

    assert _refresh(token).status_code == 401, \
        "a revoked token was traded for a live one"


def test_a_suspended_account_is_not_renewed():
    """Suspension bumps the version as well, but the route must not lean on
    that: a status set by hand (or by a path that forgot) still ends it."""
    _register("refresh-suspended@example.com")
    token = _token("refresh-suspended@example.com")
    _set("refresh-suspended@example.com", status="Suspended")

    assert _refresh(token).status_code == 401


def test_nothing_but_a_live_session_is_renewed():
    assert _refresh().status_code == 401
    assert _refresh("garbage").status_code == 401
    ticket = main.create_signup_ticket("refresh-new@example.com", "google")
    assert _refresh(ticket).status_code == 401, \
        "a half-finished signup is not a session"
    # Well signed, right version (an unknown account reads as 0), no account.
    ghost = jwt.encode({"sub": "refresh-ghost@example.com", "tv": 0,
                        "exp": int(time.time()) + 3600},
                       main.JWT_SECRET_KEY, algorithm=main.JWT_ALGORITHM)
    assert _refresh(ghost).status_code == 401


def test_logout_kills_a_renewed_token():
    """A renewed token is an ordinary session: signing out anywhere ends it
    and every copy from before it."""
    _register("refresh-leaver@example.com")
    original = _token("refresh-leaver@example.com")
    renewed = _refresh(original).json()["token"]

    assert client.post("/api/auth/logout",
                       headers=_auth(renewed)).status_code == 200
    main._TOKEN_VERSIONS.clear()   # skip the read-through cache window
    for token in (original, renewed):
        assert client.get("/api/app/user/refresh-leaver@example.com",
                          headers=_auth(token)).status_code == 401


def test_a_refused_token_is_logged_with_its_reason_and_nothing_else(caplog):
    """The 30-day expiry stayed invisible server-side for days: the only trace
    was client telemetry, and the server's 401 said the same words for a token
    that expired, one that was revoked, and one for somebody else. One line
    per path and reason now says which -- with the address templated out and
    the token never written."""
    main._REJECTION_LOGGED.clear()
    _register("refresh-logged@example.com")
    _register("refresh-other@example.com")
    token = _token("refresh-logged@example.com")
    path = "/api/app/users/refresh-logged@example.com/progress"

    def lines():
        return [r.getMessage() for r in caplog.records
                if r.name == "goyo" and "[auth]" in r.getMessage()]

    with caplog.at_level("WARNING", logger="goyo"):
        expired = _with_exp(token, int(time.time()) - 3 * _DAY - 60)
        assert client.get(path, headers=_auth(expired)).status_code == 401
        assert any("/api/app/users/{email}/progress" in m and "expired 3d ago"
                   in m for m in lines()), lines()

        # Throttled: the same path and reason again within the minute.
        before = len(lines())
        client.get(path, headers=_auth(expired))
        assert len(lines()) == before

        # Somebody else's live token, naming this account.
        other = _token("refresh-other@example.com")
        assert client.get(path, headers=_auth(other)).status_code == 401
        assert any("other account" in m for m in lines()), lines()

        # Revoked: the row moved on.
        row = _row("refresh-logged@example.com")
        _set("refresh-logged@example.com",
             token_version=int(row.token_version or 0) + 1)
        main._TOKEN_VERSIONS.clear()
        assert client.get(path, headers=_auth(token)).status_code == 401
        assert any(m.endswith(": revoked") for m in lines()), lines()

        # A body-actor route (require_self): its place id is templated too,
        # or every place would get its own line -- and its own throttle slot.
        r = client.post("/api/app/places/4242/visit", headers=_auth(expired),
                        json={"user_email": "refresh-logged@example.com",
                              "lat": 0, "lon": 0})
        assert r.status_code == 401
        assert any("/api/app/places/{id}/visit" in m for m in lines()), lines()

    for m in lines():
        assert "refresh-logged@example.com" not in m
        assert "refresh-other@example.com" not in m
        assert token not in m and expired not in m
        assert "4242" not in m


def test_refresh_sits_behind_the_sign_in_limiter():
    """Unlike logout, refresh is not exempt: a 429 here costs nothing, since
    the app keeps the token it has and tries again later. It must never be
    read as "expired" -- which is the app's side of this contract."""
    _register("refresh-crowd@example.com")
    token = _token("refresh-crowd@example.com")
    main.AccessGuardMiddleware._auth_hits.clear()
    for _ in range(main.AccessGuardMiddleware._AUTH_LIMIT):
        client.post("/api/auth/login",
                    json={"email": "nobody@example.com", "password": "x"})

    assert _refresh(token).status_code == 429
