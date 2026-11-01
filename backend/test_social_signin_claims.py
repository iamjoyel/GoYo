"""A provider has to say it verified the address before it can name an account.

Security audit 2026-10-31, finding 22 (the two server-side parts; the nonce is not here, since
it needs a new app build to send one). Google's check was `email_verified is False`, so a token
with the claim missing, or sent as the string "false", was waved through, and Apple's claim was
never read at all. Both claims arrive either as a boolean or as the string "true"/"false"
(Apple's is a string). Only a true one is accepted now; anything else, a missing claim
included, is a 401, because a sign-in wrongly refused costs one retry and one wrongly accepted
binds a stranger's address to an account.

Same DB hazard as test_auth_hardening.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_social_signin_claims.db")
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

NEWCOMER = "newcomer@example.com"
MISSING = object()

# What a provider says about the address, and whether the sign-in may go on.
CASES = [
    pytest.param(True, True, id="true"),
    pytest.param("true", True, id="string-true"),
    pytest.param(False, False, id="false"),
    pytest.param("false", False, id="string-false"),
    pytest.param(MISSING, False, id="missing"),
    pytest.param(None, False, id="null"),
]


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _clear_limiters():
    # /api/auth/* is capped at 15 a minute per IP and the limiter is process-wide.
    main.AccessGuardMiddleware._auth_hits.clear()
    yield
    main.AccessGuardMiddleware._auth_hits.clear()


def _claims(provider_claim, **extra):
    claims = {"email": NEWCOMER, "name": "New Comer", **extra}
    if provider_claim is not MISSING:
        claims["email_verified"] = provider_claim
    return claims


@pytest.mark.parametrize("claim,accepted", CASES)
def test_google_sign_in_needs_a_verified_address(monkeypatch, claim, accepted):
    monkeypatch.setattr(
        main.id_token, "verify_oauth2_token",
        lambda token, request: _claims(claim, iss="https://accounts.google.com",
                                       aud="any-client"))
    monkeypatch.setattr(main, "GOOGLE_CLIENT_IDS", [])
    r = client.post("/api/auth/google", json={"id_token": "stand-in"})
    if accepted:
        assert r.status_code == 200, r.text
        assert r.json()["status"] == "signup_required"
    else:
        assert r.status_code == 401, r.text
        assert r.json()["detail"] == "Google email is not verified"
        assert "signup_ticket" not in r.text


@pytest.mark.parametrize("claim,accepted", CASES)
def test_apple_sign_in_needs_a_verified_address(monkeypatch, claim, accepted):
    monkeypatch.setattr(main, "_verify_apple_token",
                        lambda token: _claims(claim, is_private_email="false"))
    r = client.post("/api/auth/apple", json={"identity_token": "stand-in"})
    if accepted:
        assert r.status_code == 200, r.text
        assert r.json()["status"] == "signup_required"
    else:
        assert r.status_code == 401, r.text
        assert r.json()["detail"] == "Apple email is not verified"
        assert "signup_ticket" not in r.text


def test_a_hide_my_email_address_is_verified_by_apple_and_accepted(monkeypatch):
    """Apple's relay addresses carry email_verified "true" and is_private_email "true"."""
    monkeypatch.setattr(
        main, "_verify_apple_token",
        lambda token: {"email": "abc123@privaterelay.appleid.com",
                       "email_verified": "true", "is_private_email": "true"})
    r = client.post("/api/auth/apple", json={"identity_token": "stand-in"})
    assert r.status_code == 200, r.text
    assert r.json()["status"] == "signup_required"
