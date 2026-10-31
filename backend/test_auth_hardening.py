"""The auth holes a pre-release QA pass (2026-09-12) found live in production.

Three of them, and they chained:

  * POST /api/auth/reset-password took an email and a new password and wrote
    the hash. No token, no emailed code, no old password. AccessGuardMiddleware
    only rate-limits /api/auth/*, and its admin check is an `elif` on
    /api/admin, so nothing stood in front of it at all. Two requests -- reset,
    then login -- took over any account, the admin one included.
  * PlaceSchema carried the contributor's raw email, and /api/app/places serves
    guests with no token. That was the address list to run the above against.
  * A session token carried only `sub` and `exp` and decoding never touched the
    database, so nothing could ever take one back: not logout (there was no
    logout route), not deletion, not a password change, not suspension.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file, or a bare import elsewhere in the
suite could aim it at the real database.
"""
import os
import sys
import time

import jwt
import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_auth_hardening.db")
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


@pytest.fixture(autouse=True)
def _clear_limiters():
    """Every request here comes from one IP, and /api/auth/* is capped at 15 a
    minute -- the limiter is doing its job, it just cannot tell a test suite
    from an attacker. Reset the windows and the token-version cache so each
    test starts from a clean slate."""
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()
    yield
    # And leave one. The limiter is process-wide, and the next file's
    # module-scoped fixtures run before its own per-test reset: a test that
    # filled the window here made that file's first register a 429.
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _register(email, password="hunter2", name=None):
    """An account for the tests below to sign in to. The public register route is
    gone (audit 2026-10-31, finding 2: it let a stranger claim an address before
    its owner signed in), so this writes the row an admin-added account has."""
    db = main.SessionLocal()
    try:
        user = main.User(user_name=name or email.split("@")[0], email=email,
                         password=main.get_password_hash(password), role="User",
                         status="Active", joined="2026-01-01")
        db.add(user)
        db.commit()
        db.refresh(user)
        return main.UserSchema.from_orm(user).dict()
    finally:
        db.close()


def _login(email, password):
    return client.post("/api/auth/login",
                       json={"email": email, "password": password})


def _token(email, password="hunter2"):
    r = _login(email, password)
    assert r.status_code == 200, r.text
    return r.json()["token"]


def _auth(token):
    return {"Authorization": f"Bearer {token}"}


# -- reset-password now needs both proofs ------------------------------------

def test_a_stranger_cannot_reset_someone_elses_password():
    _register("victim@example.com", "correct-horse")
    r = client.post("/api/auth/reset-password", json={
        "email": "victim@example.com", "new_password": "attacker-chosen"})
    assert r.status_code == 401, r.text
    # And the old password still works -- nothing was written.
    assert _login("victim@example.com", "correct-horse").status_code == 200
    assert _login("victim@example.com", "attacker-chosen").status_code != 200


def test_holding_a_token_is_not_enough_without_the_current_password():
    _register("holder@example.com", "correct-horse")
    token = _token("holder@example.com", "correct-horse")
    r = client.post("/api/auth/reset-password",
                    headers=_auth(token),
                    json={"email": "holder@example.com",
                          "new_password": "brand-new-one",
                          "current_password": "wrong-guess"})
    assert r.status_code == 401
    assert _login("holder@example.com", "correct-horse").status_code == 200


def test_a_token_for_one_account_cannot_reset_another():
    _register("mallory@example.com", "mallory-pw")
    _register("target@example.com", "target-pw")
    token = _token("mallory@example.com", "mallory-pw")
    r = client.post("/api/auth/reset-password",
                    headers=_auth(token),
                    json={"email": "target@example.com",
                          "new_password": "taken-over",
                          "current_password": "target-pw"})
    assert r.status_code == 401
    assert _login("target@example.com", "target-pw").status_code == 200


def test_the_owner_can_change_their_own_password():
    _register("owner@example.com", "first-pw")
    token = _token("owner@example.com", "first-pw")
    r = client.post("/api/auth/reset-password",
                    headers=_auth(token),
                    json={"email": "owner@example.com",
                          "new_password": "second-pw",
                          "current_password": "first-pw"})
    assert r.status_code == 200, r.text
    assert _login("owner@example.com", "second-pw").status_code == 200
    assert _login("owner@example.com", "first-pw").status_code != 200


def test_a_reset_cannot_sneak_past_the_minimum_length():
    _register("shorty@example.com", "long-enough")
    token = _token("shorty@example.com", "long-enough")
    r = client.post("/api/auth/reset-password",
                    headers=_auth(token),
                    json={"email": "shorty@example.com",
                          "new_password": "abc",
                          "current_password": "long-enough"})
    assert r.status_code == 400


def test_the_response_does_not_say_whether_an_account_exists():
    """The old 404-vs-200 split was an anonymous existence oracle."""
    _register("known@example.com", "known-pw")
    seen = client.post("/api/auth/reset-password", json={
        "email": "known@example.com", "new_password": "whatever1"})
    unseen = client.post("/api/auth/reset-password", json={
        "email": "never-heard-of-this@example.com",
        "new_password": "whatever1"})
    assert seen.status_code == unseen.status_code == 401
    assert seen.json() == unseen.json()


# -- the public place list is not an address book ----------------------------

def test_the_public_place_list_never_carries_a_contributors_email():
    _register("contributor@example.com", "contrib-pw")
    token = _token("contributor@example.com", "contrib-pw")
    made = client.post("/api/app/places", headers=_auth(token), json={
        "place_name": "Test Crag", "latitude": 55.94, "longitude": -3.16,
        "description": "A rock.", "created_by": "contributor@example.com"})
    assert made.status_code in (200, 201), made.text

    # As a guest, with no token at all -- the way this was harvested. Both
    # routes served the same schema, so both have to be clean.
    for path in ("/api/app/places",
                 "/api/app/places/in-bounds?south=55.0&north=56.5"
                 "&west=-4.0&east=-2.0"):
        r = client.get(path)
        assert r.status_code == 200, (path, r.text)
        assert "contributor@example.com" not in r.text, path
        for row in r.json():
            assert "created_by" not in row, path
            assert "rejection_reason" not in row, path


# -- a session token can be taken back ---------------------------------------

def test_logging_out_kills_the_token_server_side():
    _register("leaver@example.com", "leaver-pw")
    token = _token("leaver@example.com", "leaver-pw")
    ok = client.get("/api/app/user/leaver@example.com", headers=_auth(token))
    assert ok.status_code == 200

    out = client.post("/api/auth/logout", headers=_auth(token))
    assert out.status_code == 200

    main._TOKEN_VERSIONS.clear()   # skip the read-through cache window
    dead = client.get("/api/app/user/leaver@example.com", headers=_auth(token))
    assert dead.status_code == 401, "the token outlived the logout"


def test_changing_the_password_locks_out_the_old_token():
    _register("rotator@example.com", "old-pw")
    stolen = _token("rotator@example.com", "old-pw")
    fresh = _token("rotator@example.com", "old-pw")

    r = client.post("/api/auth/reset-password", headers=_auth(fresh),
                    json={"email": "rotator@example.com",
                          "new_password": "new-pw-here",
                          "current_password": "old-pw"})
    assert r.status_code == 200
    reissued = r.json().get("token")
    assert reissued, "the tab that changed the password was signed out"

    main._TOKEN_VERSIONS.clear()
    assert client.get("/api/app/user/rotator@example.com",
                      headers=_auth(stolen)).status_code == 401
    assert client.get("/api/app/user/rotator@example.com",
                      headers=_auth(reissued)).status_code == 200


def test_logout_without_a_token_is_still_a_clean_200():
    """A client that cannot log out is a client stuck on a signed-in screen."""
    assert client.post("/api/auth/logout").status_code == 200


def test_logout_can_reissue_the_passkeys_token():
    """The device passkey is a keystore copy of this same session token, so a
    plain logout would kill it too. A re-issue keeps the passkey working while
    every token the account held before the logout dies."""
    _register("keeper@example.com", "keeper-pw")
    token = _token("keeper@example.com", "keeper-pw")
    # The same session held on another phone. Two logins inside one second
    # mint byte-identical tokens, so give this copy its own expiry.
    claims = jwt.decode(token, options={"verify_signature": False})
    elsewhere = jwt.encode({"sub": claims["sub"], "tv": claims["tv"],
                            "exp": int(time.time()) + 7200},
                           main.JWT_SECRET_KEY, algorithm=main.JWT_ALGORITHM)

    r = client.post("/api/auth/logout", headers=_auth(token),
                    json={"reissue": True})
    assert r.status_code == 200, r.text
    reissued = r.json().get("token")
    assert reissued, "logout handed back no token for the passkey"
    assert reissued != token

    main._TOKEN_VERSIONS.clear()   # skip the read-through cache window
    assert client.get("/api/app/user/keeper@example.com",
                      headers=_auth(token)).status_code == 401
    assert client.get("/api/app/user/keeper@example.com",
                      headers=_auth(elsewhere)).status_code == 401, \
        "a re-issue must still sign every other copy out"
    assert client.get("/api/app/user/keeper@example.com",
                      headers=_auth(reissued)).status_code == 200


def test_a_reissued_token_never_outlives_the_one_presented():
    """Logout must never lengthen a credential. A re-issue that restarted the
    30-day clock would let anyone holding a token keep it alive forever just by
    logging out now and then."""
    _register("hourglass@example.com", "hourglass-pw")
    claims = jwt.decode(_token("hourglass@example.com", "hourglass-pw"),
                        options={"verify_signature": False})
    # An hour left, not thirty days, so a restarted clock cannot pass as equal.
    exp = int(time.time()) + 3600
    short = jwt.encode({"sub": claims["sub"], "tv": claims["tv"], "exp": exp},
                       main.JWT_SECRET_KEY, algorithm=main.JWT_ALGORITHM)

    r = client.post("/api/auth/logout", headers=_auth(short),
                    json={"reissue": True})
    assert r.status_code == 200, r.text
    reissued = r.json().get("token")
    assert reissued, "logout handed back no token to compare"
    assert jwt.decode(reissued,
                      options={"verify_signature": False})["exp"] == exp


def test_a_plain_logout_hands_back_no_token():
    """Only the passkey path asks for a re-issue. Signing out anywhere else
    must leave nothing behind that still works."""
    _register("plain@example.com", "plain-pw")
    token = _token("plain@example.com", "plain-pw")
    r = client.post("/api/auth/logout", headers=_auth(token))
    assert r.status_code == 200
    assert "token" not in r.json()

    token = _token("plain@example.com", "plain-pw")
    r = client.post("/api/auth/logout", headers=_auth(token),
                    json={"reissue": False})
    assert r.status_code == 200
    assert "token" not in r.json()
    main._TOKEN_VERSIONS.clear()   # skip the read-through cache window
    assert client.get("/api/app/user/plain@example.com",
                      headers=_auth(token)).status_code == 401


def test_reissue_needs_a_live_session():
    """A re-issue is minted only for a token that is still live. Otherwise a
    stolen token that a logout already killed could be traded in for a fresh
    one."""
    r = client.post("/api/auth/logout", json={"reissue": True})
    assert r.status_code == 200
    assert "token" not in r.json()

    _register("lapsed@example.com", "lapsed-pw")
    token = _token("lapsed@example.com", "lapsed-pw")
    assert client.post("/api/auth/logout",
                       headers=_auth(token)).status_code == 200

    main._TOKEN_VERSIONS.clear()   # skip the read-through cache window
    r = client.post("/api/auth/logout", headers=_auth(token),
                    json={"reissue": True})
    assert r.status_code == 200
    assert "token" not in r.json()


def test_reissue_does_not_trust_a_stale_version_cache():
    """bearer_email checks the token against a per-worker cache that may be 30
    seconds behind. A token revoked on ANOTHER worker still passes that check
    here, and a re-issue built on it would hand the revoked session a fresh
    token at the new version -- un-revoking it. The row decides."""
    _register("stale@example.com", "stale-pw")
    token = _token("stale@example.com", "stale-pw")
    main._TOKEN_VERSIONS.clear()
    # Warm this worker's cache with the version the token carries.
    assert client.get("/api/app/user/stale@example.com",
                      headers=_auth(token)).status_code == 200

    # Another worker revokes it: the row moves on, this cache does not.
    db = main.SessionLocal()
    try:
        user = db.query(main.User).filter(
            main.User.email == "stale@example.com").first()
        user.token_version = int(user.token_version or 0) + 1
        db.commit()
    finally:
        db.close()

    r = client.post("/api/auth/logout", headers=_auth(token),
                    json={"reissue": True})
    assert r.status_code == 200
    assert "token" not in r.json(), "a revoked token was traded for a live one"


def test_a_reissue_cannot_outlast_a_revocation_racing_it():
    """A password change reads the row, then spends a few hundred ms hashing
    before it bumps. A logout re-issue landing in that gap used to be undone:
    the change wrote back its stale version + 1 -- the very version the
    re-issue was minted at -- so that token survived the password change."""
    _register("racer@example.com", "racer-pw")
    token = _token("racer@example.com", "racer-pw")

    racing = main.SessionLocal()
    try:
        # The password change has read the row; the logout lands after it.
        user = racing.query(main.User).filter(
            main.User.email == "racer@example.com").first()

        r = client.post("/api/auth/logout", headers=_auth(token),
                        json={"reissue": True})
        reissued = r.json().get("token")
        assert reissued, "logout handed back no token to race against"

        main._bump_token_version(racing, user)   # the password change lands
        racing.commit()
    finally:
        racing.close()

    main._TOKEN_VERSIONS.clear()
    assert client.get("/api/app/user/racer@example.com",
                      headers=_auth(reissued)).status_code == 401, \
        "a revocation racing a re-issue was lost"


def test_logout_is_never_rate_limited():
    """The /api/auth/* limiter is a brute-force guard, and logout has nothing
    to guess: it acts only on a valid token. Counted against it, a sign-out
    from a busy carrier NAT got a 429 the app cannot tell from success, and
    the token it meant to kill stayed live for the rest of its 30 days."""
    _register("crowd@example.com", "crowd-pw")
    token = _token("crowd@example.com", "crowd-pw")
    main.AccessGuardMiddleware._auth_hits.clear()
    for _ in range(main.AccessGuardMiddleware._AUTH_LIMIT):
        client.post("/api/auth/login",
                    json={"email": "nobody@example.com", "password": "x"})

    r = client.post("/api/auth/logout", headers=_auth(token))
    assert r.status_code == 200, r.text
    main._TOKEN_VERSIONS.clear()
    assert client.get("/api/app/user/crowd@example.com",
                      headers=_auth(token)).status_code == 401
