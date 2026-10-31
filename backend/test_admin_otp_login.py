"""An admin signs in with the emailed code and nothing else.

Security audit 2026-10-31, finding 4. POST /api/auth/login took an email and a
password for any account, an Admin's included, and answered with a session token that
opens the whole back office (users, coins, content, safety evidence). The emailed
6-digit code was only an alternative, not a second factor, so the admin account was
as strong as the weakest password anyone ever set on it -- and the seeded one was
"admin". Now the password route refuses the Admin role outright, and the code
(request-code / verify-code) is the only way in.

What must still hold: ordinary accounts keep their password sign-in, and the code
flow still ends in a token that opens the admin API. The refusal must look exactly
like a wrong password, or this route would tell a stranger which addresses are
admins.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import re
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_otp_login.db")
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

ADMIN = "owner@example.com"
ADMIN_PW = "a-long-admin-password"
TRAVELLER = "traveller@example.com"
TRAVELLER_PW = "traveller-pw"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _clean():
    # /api/auth/* is capped at 15 a minute per IP and the limiter is process-wide.
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()
    db = main.SessionLocal()
    db.query(main.User).delete()
    db.query(main.LoginCode).delete()
    db.query(main.AuditLog).filter(main.AuditLog.action.in_(
        ("admin_password_login_refused", "admin_login", "admin_login_failed",
         "admin_code_requested"))).delete(synchronize_session=False)
    db.commit()
    db.close()
    yield
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()


def _user(email, name, role, password):
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name=name, email=email,
                         password=main.get_password_hash(password), role=role,
                         status="Active", joined="2026-01-01"))
        db.commit()
    finally:
        db.close()


def _login(email, password):
    return client.post("/api/auth/login",
                       json={"email": email, "password": password})


def _audit_rows(action, actor):
    db = main.SessionLocal()
    try:
        return (db.query(main.AuditLog)
                .filter(main.AuditLog.action == action,
                        main.AuditLog.actor == actor).all())
    finally:
        db.close()


# -- the password route is closed to admins ----------------------------------

def test_an_admin_cannot_sign_in_with_a_password():
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    r = _login(ADMIN, ADMIN_PW)                 # the RIGHT password
    assert r.status_code == 401, r.text
    assert "token" not in r.text


def test_the_refusal_is_exactly_a_wrong_passwords_answer():
    # If the three answers differed, this route would say which addresses are admins.
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    _user(TRAVELLER, "traveller", "User", TRAVELLER_PW)
    admin = _login(ADMIN, ADMIN_PW)
    wrong = _login(TRAVELLER, "not-the-password")
    nobody = _login("nobody@example.com", "whatever")
    assert admin.status_code == wrong.status_code == nobody.status_code == 401
    assert admin.json() == wrong.json() == nobody.json()


def test_a_refused_admin_password_attempt_is_audited():
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    _login(ADMIN, ADMIN_PW)
    rows = _audit_rows("admin_password_login_refused", ADMIN)
    assert len(rows) == 1 and rows[0].severity == "warning"


def test_admin_password_attempts_count_toward_the_lockout():
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    for _ in range(main._LOGIN_MAX_FAILURES):
        assert _login(ADMIN, ADMIN_PW).status_code == 401
    assert _login(ADMIN, ADMIN_PW).status_code == 429


def test_ordinary_users_still_sign_in_with_a_password():
    _user(TRAVELLER, "traveller", "User", TRAVELLER_PW)
    r = _login(TRAVELLER, TRAVELLER_PW)
    assert r.status_code == 200, r.text
    assert r.json()["token"]


# -- the security panel still sees a failed admin sign-in ---------------------

def test_the_failed_admin_login_tile_counts_every_way_a_sign_in_can_fail(monkeypatch):
    # The tile counted only the password route's 'admin_login_failed', which that
    # route no longer writes for admins: with the code as the only way in, it would
    # have read 0 while someone guessed codes.
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    headers = {"Authorization": f"Bearer {main.create_session_token(ADMIN)}"}
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None: True)

    def tile():
        r = client.get("/api/admin/analytics", headers=headers)
        assert r.status_code == 200, r.text
        return r.json()["security"]["admin_login_failed_24h"]

    before = tile()
    assert _login(ADMIN, ADMIN_PW).status_code == 401        # refused password
    client.post("/api/auth/request-code", json={"email": ADMIN})
    wrong = client.post("/api/auth/verify-code",
                        json={"email": ADMIN, "code": "not-a-code"})
    assert wrong.status_code == 401                          # wrong code
    assert tile() == before + 2


# -- the emailed code is the way in ------------------------------------------

def test_an_admin_can_sign_in_with_the_emailed_code(monkeypatch):
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    sent = []
    # Capture the mail instead of sending it.
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None:
                        sent.append((to, html)) or True)
    assert client.post("/api/auth/request-code",
                       json={"email": ADMIN}).status_code == 200
    assert sent and sent[0][0] == ADMIN
    code = re.search(r">(\d{6})</p>", sent[0][1]).group(1)

    r = client.post("/api/auth/verify-code", json={"email": ADMIN, "code": code})
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["role"] == "Admin" and body["token"]
    # ...and that token is what opens the admin API.
    stats = client.get("/api/admin/stats",
                       headers={"Authorization": f"Bearer {body['token']}"})
    assert stats.status_code == 200, stats.text
    assert len(_audit_rows("admin_login", ADMIN)) == 1
