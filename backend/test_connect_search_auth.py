"""Connect search answers only its own signed-in caller, and block never names a
handle's owner.

Security audit 2026-10-31, finding 1. Two bugs chained into an anonymous address
list:

  * GET /api/connect/search never checked who was asking. OwnershipGuardMiddleware
    only treats a query value as a claim when it contains an "@", and the handler
    neither called require_self nor loaded the caller's profile the way Discover and
    Nearby do (their _get_profile_or_404 is the only reason those two did not leak).
    So `email=x` and no token at all returned every discoverable traveller whose name
    or username matched, with no cap and no rate limit.
  * POST /api/connect/block and /unblock answered with `blocked_email`: the real
    address behind whichever opaque handle the caller sent (unblock needs no prior
    block). Handles exist so that an address never reaches a stranger; this turned
    one back into an address for any signed-in account.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file, or a bare import elsewhere in the
suite could aim it at the real database.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_connect_search_auth.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
# main.py calls load_dotenv(); on a developer machine backend/.env holds live keys.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

SEARCHER = "searcher@example.com"
TARGET = "victoria.target@example.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _clean():
    db = main.SessionLocal()
    for model in (main.ConnectBlock, main.ConnectProfile, main.User):
        db.query(model).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()
    # Looked up by name so these tests still load -- and fail on the behaviour --
    # before the limiter exists.
    getattr(main, "_CONNECT_SEARCH_HITS", {}).clear()
    yield
    getattr(main, "_CONNECT_SEARCH_HITS", {}).clear()


def _traveller(email, first, username):
    """A discoverable traveller. Returns the opaque handle clients act on."""
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name=username, email=email, password="x",
                         role="User", status="Active", joined="2026-01-01",
                         first_name=first))
        db.commit()
        db.add(main.ConnectProfile(user_email=email, display_name=first, age=30,
                                   gender="female", home_lat=55.95, home_lon=-3.19,
                                   discoverable=True, shadowbanned=False,
                                   created_at=main._now_str()))
        db.commit()
        profile = (db.query(main.ConnectProfile)
                   .filter(main.ConnectProfile.user_email == email).one())
        return main._public_id_for(db, profile)
    finally:
        db.close()


def _auth(email):
    return {"Authorization": f"Bearer {main.create_session_token(email)}"}


def _search(email_param, q, headers=None, **extra):
    return client.get("/api/connect/search",
                      params={"email": email_param, "q": q, **extra},
                      headers=headers or {})


# -- search must know who is asking ------------------------------------------

def test_search_without_a_token_returns_nobody():
    _traveller(SEARCHER, "Sam", "searcher_s")
    _traveller(TARGET, "Victoria", "victoria_v")
    # "x" has no "@", so the ownership guard never treats it as a claim.
    r = _search("x", "vic")
    assert r.status_code == 401, r.text
    assert "victoria" not in r.text.lower()


def test_search_with_a_non_address_and_another_accounts_token_is_refused():
    _traveller(SEARCHER, "Sam", "searcher_s")
    _traveller(TARGET, "Victoria", "victoria_v")
    r = _search("x", "vic", headers=_auth(SEARCHER))
    assert r.status_code == 401, r.text


def test_search_cannot_be_run_as_someone_else():
    _traveller(SEARCHER, "Sam", "searcher_s")
    _traveller(TARGET, "Victoria", "victoria_v")
    r = _search(TARGET, "sam", headers=_auth(SEARCHER))
    assert r.status_code == 401, r.text


def test_a_signed_in_traveller_still_finds_people_by_username():
    _traveller(SEARCHER, "Sam", "searcher_s")
    handle = _traveller(TARGET, "Victoria", "victoria_v")
    r = _search(SEARCHER, "victoria_v", headers=_auth(SEARCHER))
    assert r.status_code == 200, r.text
    found = r.json()["profiles"]
    assert [p["user_name"] for p in found] == ["victoria_v"]
    assert found[0]["id"] == handle
    # The handle is the only way to act on someone: never their address.
    assert "email" not in found[0]
    assert TARGET not in r.text


# -- ...and must not be a directory dump -------------------------------------

def test_search_never_returns_more_than_the_cap():
    _traveller(SEARCHER, "Sam", "searcher_s")
    for i in range(35):
        _traveller(f"crowd{i}@example.com", f"Crowd{i}", f"crowd_user_{i}")
    r = _search(SEARCHER, "crowd", headers=_auth(SEARCHER), limit=1000)
    assert r.status_code == 200, r.text
    cap = getattr(main, "CONNECT_SEARCH_MAX_RESULTS", 30)
    assert len(r.json()["profiles"]) <= cap


def test_search_is_rate_limited_per_account():
    _traveller(SEARCHER, "Sam", "searcher_s")
    _traveller(TARGET, "Victoria", "victoria_v")
    allowed = getattr(main, "_CONNECT_SEARCH_LIMIT", 60)
    for n in range(allowed):
        r = _search(SEARCHER, "vic", headers=_auth(SEARCHER))
        assert r.status_code == 200, f"search {n + 1} of {allowed}: {r.text}"
    over = _search(SEARCHER, "vic", headers=_auth(SEARCHER))
    assert over.status_code == 429, over.text
    # One account running out of searches does not slow anyone else down.
    other = _search(TARGET, "sam", headers=_auth(TARGET))
    assert other.status_code == 200, other.text


# -- block / unblock must not turn a handle back into an address -------------

def test_block_does_not_reveal_the_address_behind_a_handle():
    _traveller(SEARCHER, "Sam", "searcher_s")
    handle = _traveller(TARGET, "Victoria", "victoria_v")
    r = client.post("/api/connect/block", headers=_auth(SEARCHER),
                    json={"blocker_email": SEARCHER, "blocked_id": handle})
    assert r.status_code == 200, r.text
    assert r.json() == {"status": "blocked"}
    assert TARGET not in r.text


def test_unblock_does_not_reveal_the_address_behind_a_handle():
    _traveller(SEARCHER, "Sam", "searcher_s")
    handle = _traveller(TARGET, "Victoria", "victoria_v")
    # No prior block: the route used to answer with the address regardless.
    r = client.post("/api/connect/unblock", headers=_auth(SEARCHER),
                    json={"blocker_email": SEARCHER, "blocked_id": handle})
    assert r.status_code == 200, r.text
    assert r.json() == {"status": "unblocked"}
    assert TARGET not in r.text


def test_block_and_unblock_still_change_the_block_list():
    _traveller(SEARCHER, "Sam", "searcher_s")
    handle = _traveller(TARGET, "Victoria", "victoria_v")
    body = {"blocker_email": SEARCHER, "blocked_id": handle}

    def blocks():
        db = main.SessionLocal()
        try:
            return (db.query(main.ConnectBlock)
                    .filter(main.ConnectBlock.blocker_email == SEARCHER,
                            main.ConnectBlock.blocked_email == TARGET).count())
        finally:
            db.close()

    assert client.post("/api/connect/block", headers=_auth(SEARCHER),
                       json=body).status_code == 200
    assert blocks() == 1
    assert client.post("/api/connect/unblock", headers=_auth(SEARCHER),
                       json=body).status_code == 200
    assert blocks() == 0
