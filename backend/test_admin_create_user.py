"""Accounts come from Google or Apple sign-in, or from an admin: never from a
stranger.

Security audit 2026-10-31, finding 2. POST /api/auth/register was public: no token,
no emailed code, no age check, and it answered 200 for any address. Two things
followed from that:

  * Pre-account takeover. Register a victim's address with a password of your own;
    when the victim later signs in with Google or Apple, _find_oauth_user matches
    on the address and drops them into YOUR account, which you can still open with
    the password (and, through the master-key route, read their chats).
  * Accounts for free. Bans, shadowbans, the 18+ gate and "OAuth is the only way
    in" all assumed an account was expensive.

The only caller was the admin panel's "Add user" form, and that form is how a second
admin gets onboarded (add the user, then promote the role), so the route moves
behind AccessGuardMiddleware as POST /api/admin/users instead of disappearing.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_create_user.db")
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

ADMIN = "boss@example.com"
NEW = {"user_name": "newcomer", "email": "newcomer@example.com",
       "password": "newcomer-pw"}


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
    db.query(main.AuditLog).filter(main.AuditLog.action == "user_create").delete()
    db.commit()
    db.close()
    yield
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()


def _make_user(email, name, role="User", status="Active"):
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name=name, email=email,
                         password=main.get_password_hash("boss-pw-123"),
                         role=role, status=status, joined="2026-01-01"))
        db.commit()
    finally:
        db.close()


def _bearer(email):
    return {"Authorization": f"Bearer {main.create_session_token(email, amr='otp')}"}


def _admin():
    _make_user(ADMIN, "boss_admin", role="Admin")
    return _bearer(ADMIN)


def _row(email):
    db = main.SessionLocal()
    try:
        return db.query(main.User).filter(main.User.email == email).first()
    finally:
        db.close()


# -- the public door is shut --------------------------------------------------

def test_the_public_register_route_no_longer_exists():
    r = client.post("/api/auth/register", json=NEW)
    assert r.status_code in (404, 405), r.text
    assert _row(NEW["email"]) is None


def test_an_address_cannot_be_squatted_before_its_owner_signs_in():
    # What a squatter used to do: claim the victim's address with their own password.
    client.post("/api/auth/register", json={
        "user_name": "squatter1", "email": "future.owner@example.com",
        "password": "squatters-pw"})
    # ...then the real owner signs in with Google for the first time.
    db = main.SessionLocal()
    try:
        result = main._oauth_result(db, "google", "future.owner@example.com",
                                    "Real Owner", None)
    finally:
        db.close()
    # They must go through sign-up (name, 18+, emailed code), not land in an
    # account somebody else prepared.
    assert result.status == "signup_required"


# -- the admin door works ----------------------------------------------------

def test_an_admin_can_add_a_user():
    r = client.post("/api/admin/users", headers=_admin(), json=NEW)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["email"] == NEW["email"]
    assert body["role"] == "User" and body["status"] == "Active"
    assert "password" not in body
    row = _row(NEW["email"])
    assert row is not None and main.verify_password(NEW["password"], row.password)
    db = main.SessionLocal()
    try:
        audit = (db.query(main.AuditLog)
                 .filter(main.AuditLog.action == "user_create",
                         main.AuditLog.target == NEW["email"]).first())
    finally:
        db.close()
    assert audit is not None, "adding a user is an admin act and belongs in the audit trail"
    assert audit.actor == ADMIN


def test_an_added_user_can_sign_in_with_the_password_they_were_given():
    client.post("/api/admin/users", headers=_admin(), json=NEW)
    r = client.post("/api/auth/login", json={"email": NEW["email"],
                                             "password": NEW["password"]})
    assert r.status_code == 200, r.text
    assert r.json()["token"]


def test_adding_a_user_needs_an_admin_token():
    assert client.post("/api/admin/users", json=NEW).status_code == 401
    _make_user("plain@example.com", "plain_user")
    r = client.post("/api/admin/users", headers=_bearer("plain@example.com"),
                    json=NEW)
    assert r.status_code == 401, r.text
    assert _row(NEW["email"]) is None


@pytest.mark.parametrize("patch", [
    {"password": "short"},                  # under six characters
    {"email": "not-an-address"},            # not shaped like one
    {"user_name": "no spaces allowed"},     # letters, numbers and _ only
], ids=["short-password", "bad-email", "bad-username"])
def test_adding_a_user_keeps_the_old_validation(patch):
    r = client.post("/api/admin/users", headers=_admin(), json={**NEW, **patch})
    assert r.status_code == 400, r.text
    assert _row(NEW["email"]) is None


def test_adding_the_same_address_twice_is_refused():
    headers = _admin()
    assert client.post("/api/admin/users", headers=headers,
                       json=NEW).status_code == 200
    again = client.post("/api/admin/users", headers=headers,
                        json={**NEW, "user_name": "someone_else"})
    assert again.status_code == 409, again.text
    assert again.json() == {"detail": main.ADDRESS_UNAVAILABLE}
