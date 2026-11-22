"""A password longer than bcrypt can hash is a 400 with a reason, not a 500.

bcrypt 5.0.0 (pinned since the first commit) raises
`ValueError: password cannot be longer than 72 bytes` where older releases
silently truncated. get_password_hash called it with whatever arrived, and the two
routes that take a new password from a person -- an admin adding an account, and
someone changing their own -- only checked the 6-character floor. So a long
passphrase came back as a 500 the panel could not explain.

The limit is in BYTES of UTF-8, not characters: 25 copies of a 3-byte character
is 25 characters and 75 bytes. These tests use the real bcrypt, not a stand-in,
so they prove the limit the library actually enforces.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_password_length.db")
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
import bcrypt  # noqa: E402
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

# A crash must show up as the 500 a caller would see, not as an exception
# raised into the test, so the assertion says what went wrong.
client = TestClient(main.app, raise_server_exceptions=False)

ADMIN = "boss@example.com"
EURO = "€"                     # 3 bytes in UTF-8
ASCII_72 = "p" * 72
ASCII_73 = "p" * 73
MULTI_72 = EURO * 24                # 24 characters, 72 bytes
MULTI_75 = EURO * 25                # 25 characters, 75 bytes


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _reset():
    # /api/auth/* is capped at 15 a minute per IP and the limiter is process-wide.
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()
    db = main.SessionLocal()
    db.query(main.User).delete()
    db.commit()
    db.close()


@pytest.fixture(autouse=True)
def _clean():
    # Both ends: CI runs every file against one database, and a row left here
    # is a unique-name clash for the next file's own "owner".
    _reset()
    yield
    _reset()


def _make_user(email, name, password, role="User"):
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name=name, email=email,
                         password=main.get_password_hash(password),
                         role=role, status="Active", joined="2026-01-01"))
        db.commit()
    finally:
        db.close()


def _admin():
    _make_user(ADMIN, "boss_admin", "boss-pw-123", role="Admin")
    return {"Authorization":
            f"Bearer {main.create_session_token(ADMIN, amr='otp')}"}


def _row(email):
    db = main.SessionLocal()
    try:
        return db.query(main.User).filter(main.User.email == email).first()
    finally:
        db.close()


def _login(email, password):
    return client.post("/api/auth/login",
                       json={"email": email, "password": password})


def _add_user(password, email="newcomer@example.com"):
    return client.post("/api/admin/users", headers=_admin(), json={
        "user_name": "newcomer", "email": email, "password": password})


def _change_password(email, current, new):
    r = _login(email, current)
    assert r.status_code == 200, r.text
    return client.post(
        "/api/auth/reset-password",
        headers={"Authorization": f"Bearer {r.json()['token']}"},
        json={"email": email, "new_password": new,
              "current_password": current})


# -- the premise --------------------------------------------------------------

def test_the_installed_bcrypt_refuses_more_than_72_bytes():
    # If this ever stops raising, the library went back to truncating and the
    # guard below is what keeps two different passwords from becoming one.
    salt = bcrypt.gensalt(rounds=4)
    bcrypt.hashpw(ASCII_72.encode("utf-8"), salt)
    with pytest.raises(ValueError):
        bcrypt.hashpw(ASCII_73.encode("utf-8"), salt)
    assert main.bcrypt is bcrypt


# -- an admin adding an account ------------------------------------------------

@pytest.mark.parametrize("password", [ASCII_73, MULTI_75],
                         ids=["73-ascii-bytes", "25-three-byte-chars"])
def test_adding_a_user_with_an_over_long_password_is_a_400(password):
    r = _add_user(password)
    assert r.status_code == 400, r.text
    assert "72" in r.json()["detail"]
    assert _row("newcomer@example.com") is None


@pytest.mark.parametrize("password", [ASCII_72, MULTI_72],
                         ids=["72-ascii-bytes", "24-three-byte-chars"])
def test_a_72_byte_password_still_makes_an_account_that_signs_in(password):
    r = _add_user(password)
    assert r.status_code == 200, r.text
    assert _login("newcomer@example.com", password).status_code == 200


# -- changing your own password -----------------------------------------------

@pytest.mark.parametrize("password", [ASCII_73, MULTI_75],
                         ids=["73-ascii-bytes", "25-three-byte-chars"])
def test_changing_to_an_over_long_password_is_a_400(password):
    _make_user("owner@example.com", "owner", "first-pw")
    r = _change_password("owner@example.com", "first-pw", password)
    assert r.status_code == 400, r.text
    assert "72" in r.json()["detail"]
    # Nothing was written: the old password still opens the account.
    assert _login("owner@example.com", "first-pw").status_code == 200


@pytest.mark.parametrize("password", [ASCII_72, MULTI_72],
                         ids=["72-ascii-bytes", "24-three-byte-chars"])
def test_changing_to_a_72_byte_password_still_works(password):
    _make_user("owner@example.com", "owner", "first-pw")
    r = _change_password("owner@example.com", "first-pw", password)
    assert r.status_code == 200, r.text
    assert _login("owner@example.com", password).status_code == 200
    assert _login("owner@example.com", "first-pw").status_code != 200


def test_both_routes_give_the_same_reason():
    added = _add_user(MULTI_75)
    _make_user("owner@example.com", "owner", "first-pw")
    changed = _change_password("owner@example.com", "first-pw", MULTI_75)
    assert added.status_code == changed.status_code == 400
    assert added.json()["detail"] == changed.json()["detail"]


# -- signing in ---------------------------------------------------------------

def test_signing_in_with_an_over_long_password_is_a_plain_wrong_password():
    # No stored hash can come from more than 72 bytes (the hash call refuses
    # first), so this can only ever be a wrong password: a 401, never a 500.
    _make_user("owner@example.com", "owner", ASCII_72)
    assert _login("owner@example.com", ASCII_73).status_code == 401
    assert _login("owner@example.com", ASCII_72).status_code == 200
