"""A session has an absolute lifetime, and an admin's is hours.

Security audit 2026-10-31, finding 19 and the token half of finding 16. A token could be
renewed forever: POST /api/auth/refresh traded any live token for 30 fresh days, so a token
lifted once stayed good for as long as it was used (or, for an attacker who renewed it before
it lapsed, for as long as they liked). The dashboard's code-signed session was the same 30
days, held in localStorage.

Now every token carries `auth_time`, when the sign-in that began the session happened, and
every re-issue (refresh, logout's re-issue, a password change, a login-email change) carries it
forward and never resets it. A session ends SESSION_MAX_DAYS after that sign-in however it was
renewed, and an admin's code-signed session (amr "otp") ends ADMIN_SESSION_HOURS after it and
cannot be refreshed at all. A token minted before this change has no `auth_time`: it keeps
working, and the first renewal starts its clock, so nobody is signed out by the deploy.

Same DB hazard as test_session_refresh.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import re
import sys
import time

import jwt
import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_session_limits.db")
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

_HOUR = 3600
_DAY = 86400
# By name with a fallback, so the file loads (and fails on behaviour) before the limits exist.
MAX_DAYS = getattr(main, "SESSION_MAX_DAYS", 180)
ADMIN_HOURS = getattr(main, "ADMIN_SESSION_HOURS", 12)

TRAVELLER = "traveller@example.com"
TRAVELLER_PW = "traveller-pw"
ADMIN = "owner@example.com"
ADMIN_PW = "a-long-admin-password"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _clean():
    def _reset():
        main.AccessGuardMiddleware._auth_hits.clear()
        main._LOGIN_FAILURES.clear()
        main._TOKEN_VERSIONS.clear()
        getattr(main, "_CODE_FAILURES", {}).clear()
        db = main.SessionLocal()
        db.query(main.User).delete()
        db.query(main.LoginCode).delete()
        db.commit()
        db.close()
    _reset()
    for email, role, pw in ((TRAVELLER, "User", TRAVELLER_PW), (ADMIN, "Admin", ADMIN_PW)):
        db = main.SessionLocal()
        db.add(main.User(user_name=email.split("@")[0], email=email,
                         password=main.get_password_hash(pw), role=role,
                         status="Active", joined="2026-01-01"))
        db.commit()
        db.close()
    yield
    _reset()          # the CI run shares one database across files: leave no rows behind


def _version(email):
    db = main.SessionLocal()
    try:
        return int(db.query(main.User).filter(main.User.email == email)
                   .one().token_version or 0)
    finally:
        db.close()


def _mint(email, *, auth_time=None, exp=None, amr=None):
    """A session token built by hand, claim for claim."""
    payload = {"sub": email, "tv": _version(email),
               "exp": exp if exp is not None else int(time.time()) + 10 * _DAY}
    if auth_time is not None:
        payload["auth_time"] = auth_time
    if amr:
        payload["amr"] = amr
    return jwt.encode(payload, main.JWT_SECRET_KEY, algorithm=main.JWT_ALGORITHM)


def _claims(token):
    return jwt.decode(token, options={"verify_signature": False})


def _bearer(token):
    return {"Authorization": f"Bearer {token}"}


def _lives(token):
    return client.get(f"/api/app/user/{TRAVELLER}",
                      headers=_bearer(token)).status_code == 200


def _opens_admin_api(token):
    return client.get("/api/admin/stats", headers=_bearer(token)).status_code == 200


def _sign_in_with_code(monkeypatch):
    sent = []
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None:
                        sent.append((to, html)) or True)
    assert client.post("/api/auth/request-code",
                       json={"email": ADMIN}).status_code == 200
    code = re.search(r">(\d{6})</p>", sent[0][1]).group(1)
    r = client.post("/api/auth/verify-code", json={"email": ADMIN, "code": code})
    assert r.status_code == 200, r.text
    return r.json()["token"]


# -- a traveller's session ------------------------------------------------------

def test_a_sign_in_stamps_when_the_session_began():
    r = client.post("/api/auth/login",
                    json={"email": TRAVELLER, "password": TRAVELLER_PW})
    assert r.status_code == 200, r.text
    began = _claims(r.json()["token"]).get("auth_time")
    assert began is not None, "a session token must say when its sign-in happened"
    assert abs(began - time.time()) < 10


def test_a_refresh_keeps_the_time_the_session_began():
    began = int(time.time()) - 40 * _DAY
    r = client.post("/api/auth/refresh",
                    headers=_bearer(_mint(TRAVELLER, auth_time=began)))
    assert r.status_code == 200, r.text
    assert _claims(r.json()["token"]).get("auth_time") == began, \
        "a renewal must not restart the clock it is measured by"


def test_a_session_past_the_limit_is_refused_though_its_exp_is_later():
    began = int(time.time()) - (MAX_DAYS + 1) * _DAY
    old = _mint(TRAVELLER, auth_time=began, exp=int(time.time()) + 20 * _DAY)
    assert not _lives(old), "a session older than the limit still opens the account"
    assert client.post("/api/auth/refresh", headers=_bearer(old)).status_code == 401


def test_a_session_just_inside_the_limit_works_but_its_renewal_stops_at_the_limit():
    began = int(time.time()) - (MAX_DAYS - 5) * _DAY
    token = _mint(TRAVELLER, auth_time=began)
    assert _lives(token)
    r = client.post("/api/auth/refresh", headers=_bearer(token))
    assert r.status_code == 200, r.text
    renewed = _claims(r.json()["token"])
    assert renewed["exp"] <= began + MAX_DAYS * _DAY + 2, \
        "a renewal must not carry the token past the limit of the session it renews"
    assert renewed["exp"] > time.time(), "and it must still be a live token"


def test_a_token_from_before_this_change_keeps_working_and_is_stamped_on_renewal():
    legacy = _mint(TRAVELLER)                  # no auth_time, as every token in the wild
    assert _claims(legacy).get("auth_time") is None
    assert _lives(legacy), "the deploy must not sign anyone out"
    r = client.post("/api/auth/refresh", headers=_bearer(legacy))
    assert r.status_code == 200, r.text
    renewed = _claims(r.json()["token"])
    assert abs(renewed.get("auth_time", 0) - time.time()) < 10, \
        "the first renewal starts the clock"
    assert renewed["exp"] >= time.time() + 29.9 * _DAY


def test_logouts_reissue_keeps_the_time_the_session_began():
    began = int(time.time()) - 40 * _DAY
    r = client.post("/api/auth/logout", json={"reissue": True},
                    headers=_bearer(_mint(TRAVELLER, auth_time=began)))
    assert r.status_code == 200, r.text
    assert _claims(r.json()["token"]).get("auth_time") == began


def test_a_password_change_keeps_the_time_the_session_began():
    began = int(time.time()) - 40 * _DAY
    r = client.post("/api/auth/reset-password",
                    headers=_bearer(_mint(TRAVELLER, auth_time=began)),
                    json={"email": TRAVELLER, "current_password": TRAVELLER_PW,
                          "new_password": "another-password"})
    assert r.status_code == 200, r.text
    assert _claims(r.json()["token"]).get("auth_time") == began


def test_the_log_says_why_a_session_that_is_too_old_was_refused(caplog):
    began = int(time.time()) - (MAX_DAYS + 1) * _DAY
    old = _mint(TRAVELLER, auth_time=began, exp=int(time.time()) + 20 * _DAY)
    main._REJECTION_LOGGED.clear()
    with caplog.at_level("WARNING", logger="goyo"):
        assert not _lives(old)
    assert any("session too old" in rec.getMessage() for rec in caplog.records), \
        [rec.getMessage() for rec in caplog.records]
    assert old not in caplog.text


# -- an admin's session ---------------------------------------------------------

def test_a_code_signed_session_lasts_hours_not_a_month():
    token = main.create_session_token(ADMIN, _version(ADMIN), amr="otp")
    left = _claims(token)["exp"] - time.time()
    assert ADMIN_HOURS * _HOUR - 60 <= left <= ADMIN_HOURS * _HOUR + 60, left


def test_signing_in_with_the_emailed_code_gives_that_short_session(monkeypatch):
    token = _sign_in_with_code(monkeypatch)
    claims = _claims(token)
    assert claims["exp"] - time.time() <= ADMIN_HOURS * _HOUR + 60
    assert abs(claims.get("auth_time", 0) - time.time()) < 10
    assert _opens_admin_api(token)


def test_an_admin_session_past_its_hours_is_refused_though_its_exp_is_later():
    began = int(time.time()) - (ADMIN_HOURS + 1) * _HOUR
    stale = _mint(ADMIN, amr="otp", auth_time=began,
                  exp=int(time.time()) + 20 * _HOUR)
    assert not _opens_admin_api(stale)
    fresh = _mint(ADMIN, amr="otp", auth_time=int(time.time()) - _HOUR,
                  exp=int(time.time()) + 20 * _HOUR)
    assert _opens_admin_api(fresh), "an hour into the session is nowhere near its end"


def test_an_admin_session_cannot_be_refreshed():
    token = main.create_session_token(ADMIN, _version(ADMIN), amr="otp")
    r = client.post("/api/auth/refresh", headers=_bearer(token))
    assert r.status_code == 401, "an admin session is renewed by signing in again"


def test_changing_the_login_email_hands_back_no_session_to_extend(monkeypatch):
    """The change used to re-issue a token (keeping `auth_time`, so it bought no
    hours). It now ends every session and returns none: there is nothing left to
    extend, and the admin signs in again at the new address."""
    # Switched off in production for now (test_admin_email_change.py says why).
    monkeypatch.setattr(main, "ADMIN_EMAIL_RENAME_ENABLED", True, raising=False)
    monkeypatch.setattr(main, "account_cutover_status",
                        lambda db: {"ok": True, "checks": {}}, raising=False)
    monkeypatch.setattr(main, "_address_blockers", lambda *a, **k: [],
                        raising=False)   # see test_admin_email_change._clean
    sent = []
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None:
                        sent.append(html) or True)
    code = lambda: re.search(r">(\d{6})</p>", sent[-1]).group(1)  # noqa: E731
    began = int(time.time()) - 10 * _HOUR
    token = _mint(ADMIN, amr="otp", auth_time=began, exp=int(time.time()) + 2 * _HOUR)
    new = {"new_email": "renamed.owner@example.com"}
    assert client.post("/api/admin/login-email/start", headers=_bearer(token),
                       json=new).status_code == 200
    assert client.post("/api/admin/login-email/verify-current", headers=_bearer(token),
                       json={**new, "code": code()}).status_code == 200
    r = client.post("/api/admin/login-email/confirm", headers=_bearer(token),
                    json={**new, "code": code()})
    assert r.status_code == 200, r.text
    assert "token" not in r.json()
    assert not _opens_admin_api(token)
