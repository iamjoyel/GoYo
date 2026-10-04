"""Conditional requests on the places list (`GET /api/app/places`).

The app re-reads this list on every Explore open, wizard start and itinerary
rebuild. The guest list has long carried a weak ETag, so an unchanged list
costs a 304 rather than the whole body. The signed-in variant (`?email=`,
which adds the caller's own pending submissions) carried none, so every
signed-in revalidation downloaded every place again -- and signed-in callers
are the ones the app now sends there.

These tests hold the signed-in variant to the same contract, 200 with an ETag
and a 304 carrying that ETag on a match, plus the two properties that make a
per-user ETag safe:

  * it follows the caller's own pending places and nobody else's, so a fresh
    submission shows at once and a stranger's never costs you a download;
  * the body is the caller's alone, so it is `private` -- a shared cache must
    never hand one traveller's pending spot to the next.

The guest 304 now repeats its ETag as well: RFC 9110 asks a 304 to carry the
validator a 200 would have, and a client that refreshes its stored copy from
the 304 has nothing to refresh it with otherwise.

Same database hazard as test_feedback.py: other modules import `main` bare, so
a full-suite run must set GOYO_DATABASE_URL in the shell before pytest starts.
The guard below only protects a solo run of this file.
"""
import itertools
import os
import sys
import uuid

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_places_etag.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

# In CI every module shares one database, so accounts are unique per run and
# no test assumes it can see every place there is.
_RUN = uuid.uuid4().hex[:8]
_seq = itertools.count(1)


def teardown_module(module):
    """Only ever removes the scratch path this file invented."""
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── Fixtures/helpers ─────────────────────────────────────────────────────────

@pytest.fixture(autouse=True)
def _fresh_guest_cache():
    """The guest list is served from a per-process cache that only the place
    routes invalidate; rows inserted directly below would otherwise stay
    invisible to it for up to 30 s."""
    main._invalidate_places_cache()
    yield
    main._invalidate_places_cache()


def _account() -> tuple[str, dict]:
    """A fresh signed-in account: its email and its Bearer header."""
    email = f"places_etag_{_RUN}_{next(_seq)}@test.com"
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name=email.split("@")[0], email=email,
                         role="User", status="Active"))
        db.commit()
    finally:
        db.close()
    return email, {"Authorization": f"Bearer {main.create_session_token(email)}"}


def _add_place(status="approved", created_by=None, categories=()) -> int:
    n = next(_seq)
    db = main.SessionLocal()
    try:
        place = main.Place(latitude=-30.0 - n * 0.01, longitude=20.0 + n * 0.01,
                           place_name=f"ETag Spot {_RUN} {n}", status=status,
                           created_by=created_by)
        # Same get-or-create as test_app_home.py's _place: a name is unique.
        for name in categories:
            cat = db.query(main.Category).filter(
                main.Category.name == name).first()
            if cat is None:
                cat = main.Category(name=name, icon_name=name.lower())
                db.add(cat)
                db.flush()
            place.categories.append(cat)
        db.add(place)
        db.commit()
        return place.id
    finally:
        db.close()


def _mine(email, headers, etag=None, **params):
    if etag is not None:
        headers = {**headers, "If-None-Match": etag}
    return client.get("/api/app/places", params={"email": email, **params},
                      headers=headers)


# ── Signed-in list ───────────────────────────────────────────────────────────

def test_the_signed_in_list_carries_a_private_etag():
    me, auth = _account()
    pending = _add_place(status="pending", created_by=me)
    res = _mine(me, auth)
    assert res.status_code == 200, res.text
    etag = res.headers.get("etag")
    assert etag and etag.startswith('W/"'), res.headers
    cache = res.headers.get("cache-control", "")
    assert "private" in cache and "no-cache" in cache
    assert "public" not in cache
    # The body is what it always was: the caller's own pending spot is in it,
    # and the contributor's address is still never serialised.
    by_id = {p["id"]: p for p in res.json()}
    assert by_id[pending]["status"] == "pending"
    assert "created_by" not in by_id[pending]


def test_a_matching_if_none_match_is_a_304_with_the_same_etag():
    me, auth = _account()
    _add_place(status="pending", created_by=me)
    etag = _mine(me, auth).headers["etag"]
    res = _mine(me, auth, etag=etag)
    assert res.status_code == 304
    assert res.headers.get("etag") == etag
    assert "private" in res.headers.get("cache-control", "")
    assert res.content == b""


def test_a_stale_if_none_match_gets_the_whole_list():
    me, auth = _account()
    first = _mine(me, auth)
    res = _mine(me, auth, etag='W/"not-the-current-list"')
    assert res.status_code == 200, res.text
    assert res.headers.get("etag") == first.headers["etag"]
    assert res.json() == first.json()


def test_the_callers_new_pending_place_changes_the_etag():
    me, auth = _account()
    before = _mine(me, auth).headers["etag"]
    pending = _add_place(status="pending", created_by=me)
    res = _mine(me, auth, etag=before)
    assert res.status_code == 200, res.text
    assert res.headers["etag"] != before
    assert pending in {p["id"] for p in res.json()}


def test_someone_elses_pending_place_leaves_the_etag_alone():
    me, auth = _account()
    stranger, _ = _account()
    before = _mine(me, auth).headers["etag"]
    _add_place(status="pending", created_by=stranger)
    res = _mine(me, auth, etag=before)
    assert res.status_code == 304
    assert res.headers.get("etag") == before


def test_each_page_has_its_own_etag():
    """The ETag covers exactly the page returned, so a client holding page
    one's validator can never be told page two is unchanged."""
    me, auth = _account()
    _add_place()
    _add_place()
    first = _mine(me, auth, limit=1, offset=0)
    second = _mine(me, auth, limit=1, offset=1)
    assert first.status_code == second.status_code == 200
    assert first.headers["etag"] != second.headers["etag"]
    res = _mine(me, auth, etag=first.headers["etag"], limit=1, offset=1)
    assert res.status_code == 200
    assert res.json() == second.json()


def test_a_caller_with_nothing_pending_gets_the_guest_body():
    """Same rows, same order, same fields as the guest list -- the signed-in
    path builds its body the way the guest path does. The place carries two
    categories so the nested list is part of the byte-for-byte comparison."""
    me, auth = _account()
    tagged = _add_place(categories=(f"ETag Beach {_RUN}",
                                    f"ETag Castle {_RUN}"))
    mine = _mine(me, auth)
    guest = client.get("/api/app/places")
    assert mine.status_code == guest.status_code == 200
    assert mine.content == guest.content
    by_id = {p["id"]: p for p in mine.json()}
    assert {c["name"] for c in by_id[tagged]["categories"]} == {
        f"ETag Beach {_RUN}", f"ETag Castle {_RUN}"}


# ── Guest list ───────────────────────────────────────────────────────────────

def test_the_guest_list_keeps_its_public_etag():
    _add_place()
    res = client.get("/api/app/places")
    assert res.status_code == 200, res.text
    assert res.headers.get("etag", "").startswith('W/"')
    assert res.headers.get("cache-control") == "public, max-age=30"


def test_the_guest_304_repeats_its_etag():
    _add_place()
    etag = client.get("/api/app/places").headers["etag"]
    res = client.get("/api/app/places", headers={"If-None-Match": etag})
    assert res.status_code == 304
    assert res.headers.get("etag") == etag
    assert res.content == b""
