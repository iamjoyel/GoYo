"""A spot's rating must be an exact blend of real 1-5 ratings, whatever is sent
and however many people send it at once.

Two bugs in POST /api/app/places/{id}/rate:

1. Non-finite ratings. The range check was `rating < 1 or rating > 5`, and both
   comparisons are false for NaN, so `?rating=NaN` was stored. Postgres float
   columns keep NaN and +/-Infinity, and recalc_place_rating folded the value
   into Place.rating: one request made a spot's average NaN for everyone. The
   route now wants a finite number from 1 to 5, Postgres refuses anything else
   with a CHECK constraint, and repair_place_ratings() removes rows written
   before it (deleting them: a NaN or out-of-range rating says nothing that
   could be kept) and recalculates the places they were part of.

2. Concurrent ratings. Each request saved its rating, summed the ratings it
   could see and wrote that onto the place, so two requests at once could each
   miss the other's rating and leave the count one short. Two first ratings
   from one account both found no row and both inserted; the loser died on the
   unique key with a 500. Rating changes now hold the place row (FOR UPDATE)
   from before the write to the commit, the rating is upserted on its owner
   key, and the cache is cleared only after the commit.

The hermetic tests run on SQLite. The Postgres tests need a throwaway database
in GOYO_TEST_POSTGRES_URL, as in CI: SQLite has no FOR UPDATE, stores NaN as
NULL, and has no CHECK constraint here.
"""
import math
import os
import sys
import threading
import uuid

import pytest

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_rating_integrity.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _var in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
             "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
             "GOYO_R2_PUBLIC_BASE", "GOYO_CF_ZONE_ID", "GOYO_CF_PURGE_TOKEN",
             "GOYO_RESEND_API_KEY"):
    os.environ[_var] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sqlalchemy import create_engine, func, text  # noqa: E402
from sqlalchemy.exc import IntegrityError  # noqa: E402
from sqlalchemy.orm import sessionmaker  # noqa: E402
from starlette.requests import Request  # noqa: E402

import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)
LAT, LON = 48.8584, 2.2945


def _addr(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}@ratings.test"


@pytest.fixture(autouse=True)
def _quiet():
    main._TOKEN_VERSIONS.clear()
    main.AccessGuardMiddleware._auth_hits.clear()
    yield
    main._TOKEN_VERSIONS.clear()


def _user_row(email, uid=None):
    return main.User(id=uid, user_name="u" + uuid.uuid4().hex[:12],
                     email=email, password="x", role="User", status="Active",
                     joined="2026-01-01")


def _account(email=None):
    email = email or _addr("rater")
    with main.SessionLocal() as db:
        u = _user_row(email)
        db.add(u)
        db.commit()
        token = main.create_session_token(email, 0, uid=u.id,
                                          es=u.email_since)
        return {"email": email, "id": u.id,
                "headers": {"Authorization": f"Bearer {token}"}}


def _place_row(seed_rating=0.0, seed_count=0):
    # places are unique on (latitude, longitude): a spot of its own per test.
    return main.Place(place_name="Rated " + uuid.uuid4().hex[:6],
                      latitude=LAT + uuid.uuid4().int % 10**6 / 10**9,
                      longitude=LON, description="x", rating=0,
                      num_ratings=0, status="approved",
                      created_at="2026-01-01", created_by="admin@goyo.com",
                      seed_rating=seed_rating, seed_count=seed_count)


def _spot(seed_rating=0.0, seed_count=0):
    with main.SessionLocal() as db:
        p = _place_row(seed_rating, seed_count)
        db.add(p)
        db.commit()
        main.recalc_place_rating(db, p)
        db.commit()
        return p.id


def _visited(db, account_email, uid, place_id):
    db.add(main.PlaceVisit(user_email=account_email, place_id=place_id,
                           visited_at="2026-01-02", user_id=uid,
                           owner_state="owned"))
    db.commit()


def _rate(account, place_id, rating):
    return client.post(f"/api/app/places/{place_id}/rate",
                       params={"rating": rating,
                               "user_email": account["email"]},
                       headers=account["headers"])


def _state(place_id, db=None):
    """(Place.rating, Place.num_ratings, sorted stored ratings)."""
    own = db is None
    db = db or main.SessionLocal()
    try:
        db.expire_all()
        p = db.get(main.Place, place_id)
        stored = sorted(r for (r,) in db.query(main.PlaceRating.rating).filter(
            main.PlaceRating.place_id == place_id))
        return p.rating, p.num_ratings, stored
    finally:
        if own:
            db.close()


@pytest.fixture()
def rated_spot():
    """A spot with a seed (4.0 from 2 people) and one real rating of 4 from
    `account`, who has visited it and may rate it again."""
    account = _account()
    pid = _spot(seed_rating=4.0, seed_count=2)
    with main.SessionLocal() as db:
        _visited(db, account["email"], account["id"], pid)
    r = _rate(account, pid, 4)
    assert r.status_code == 200, r.text
    assert _state(pid) == (4.0, 3, [4.0])
    return account, pid


# ── 1. Only a finite number from 1 to 5 is a rating ──────────────────────────

# Query strings carry these the way the app would send a broken value; the
# float parser turns "NaN", "inf", "Infinity" and "-Infinity" into the floats.
@pytest.mark.parametrize("bad", ["NaN", "nan", "inf", "Infinity",
                                 "-Infinity", "-inf", "0.99", "5.01", "0",
                                 "-3", "1e308", "1e309"])
def test_a_rating_that_is_not_a_finite_1_to_5_changes_nothing(rated_spot, bad):
    account, pid = rated_spot
    before = _state(pid)
    r = _rate(account, pid, bad)
    assert r.status_code in (400, 422), r.text
    assert _state(pid) == before


@pytest.mark.parametrize("bad", ["NaN", "Infinity", "-Infinity", "0.99"])
def test_a_refused_first_rating_writes_no_row(bad):
    account = _account()
    pid = _spot(seed_rating=3.0, seed_count=4)
    with main.SessionLocal() as db:
        _visited(db, account["email"], account["id"], pid)
    before = _state(pid)
    assert before == (3.0, 4, [])
    r = _rate(account, pid, bad)
    assert r.status_code in (400, 422), r.text
    assert _state(pid) == before


@pytest.mark.parametrize("good,avg", [(1, 3.0), (5, 4.33), (3.5, 3.83),
                                      ("1.0", 3.0), ("5", 4.33)])
def test_a_finite_rating_from_1_to_5_is_stored_and_blended(rated_spot, good,
                                                           avg):
    """Replaces this account's 4: seed 4.0 x 2 plus the new value, over 3."""
    account, pid = rated_spot
    r = _rate(account, pid, good)
    assert r.status_code == 200, r.text
    assert r.json()["rating"] == avg
    assert r.json()["num_ratings"] == 3
    assert _state(pid) == (avg, 3, [float(good)])


def test_rating_again_replaces_the_account_s_rating():
    account = _account()
    pid = _spot()
    with main.SessionLocal() as db:
        _visited(db, account["email"], account["id"], pid)
    for value in (2, 5, 3.5):
        assert _rate(account, pid, value).status_code == 200
    assert _state(pid) == (3.5, 1, [3.5])


def test_two_accounts_are_both_counted():
    a, b = _account(), _account()
    pid = _spot()
    with main.SessionLocal() as db:
        _visited(db, a["email"], a["id"], pid)
        _visited(db, b["email"], b["id"], pid)
    assert _rate(a, pid, 2).status_code == 200
    r = _rate(b, pid, 5)
    assert r.status_code == 200
    assert (r.json()["rating"], r.json()["num_ratings"]) == (3.5, 2)
    assert _state(pid) == (3.5, 2, [2.0, 5.0])


def test_a_rating_refreshes_the_public_places_list():
    a = _account()
    pid = _spot()
    with main.SessionLocal() as db:
        _visited(db, a["email"], a["id"], pid)
    listed = {p["id"]: p for p in client.get("/api/app/places").json()}
    assert listed[pid]["num_ratings"] == 0
    assert _rate(a, pid, 5).status_code == 200
    listed = {p["id"]: p for p in client.get("/api/app/places").json()}
    assert (listed[pid]["rating"], listed[pid]["num_ratings"]) == (5.0, 1)


# ── 1b. Rows written before the check are repaired at startup ────────────────

def _raw_rating(db, place_id, value, uid=None, email=None):
    """A rating row as the old code could leave it, written past the route."""
    email = email or _addr("legacy")
    db.add(main.PlaceRating(user_email=email, place_id=place_id,
                            rating=value, user_id=uid,
                            owner_state="owned" if uid else "unowned"))
    db.commit()


def test_repair_removes_out_of_range_ratings_and_recalculates():
    """SQLite stores NaN as NULL, which the NOT NULL column refuses, so the
    non-finite rows it can hold are the infinities; the Postgres test below
    covers NaN."""
    pid = _spot(seed_rating=4.0, seed_count=1)
    clean = _spot()
    with main.SessionLocal() as db:
        for value in (2.0, 0.0, 7.5, math.inf, -math.inf):
            _raw_rating(db, pid, value)
        _raw_rating(db, clean, 3.0)
        p = db.get(main.Place, pid)
        p.rating, p.num_ratings = 99.0, 99       # what the old sums left
        db.commit()

    # Totals are only bounded below: CI runs every file against one database.
    report = main.repair_place_ratings(main.engine)
    assert report["deleted"] >= 4
    assert report["owner_index"] is True
    assert pid in report["places"]
    assert clean not in report["places"]
    # seed 4.0 x 1 plus the one real 2.0 that was fine.
    assert _state(pid) == (3.0, 2, [2.0])
    assert _state(clean)[2] == [3.0]

    # Idempotent: nothing left to do.
    again = main.repair_place_ratings(main.engine)
    assert again["deleted"] == 0
    assert pid not in again["places"]
    assert _state(pid) == (3.0, 2, [2.0])


def test_a_clash_with_an_unsettled_row_for_the_address_is_a_409():
    """A row for this address and spot from before account-ID ownership, not
    settled yet (no owner): the upsert's target is the owner key, so the
    address key refuses the insert. A 409 with nothing changed, not a 500."""
    account = _account()
    pid = _spot(seed_rating=4.0, seed_count=2)
    with main.SessionLocal() as db:
        _visited(db, account["email"], account["id"], pid)
        db.add(main.PlaceRating(user_email=account["email"], place_id=pid,
                                rating=2.0, user_id=None, owner_state=None))
        db.commit()
    before = _state(pid)
    r = _rate(account, pid, 5)
    assert r.status_code == 409, r.text
    assert _state(pid) == before
    with main.SessionLocal() as db:
        db.query(main.PlaceRating).filter(
            main.PlaceRating.place_id == pid).delete()
        db.commit()


def test_a_spot_rejected_before_the_lock_is_not_rated(monkeypatch):
    """Visibility is checked again once the place row is held."""
    account = _account()
    pid = _spot()
    with main.SessionLocal() as db:
        _visited(db, account["email"], account["id"], pid)
    real_hold = main._hold_account_address

    def hold(db, uid, address):
        with main.SessionLocal() as other:
            other.get(main.Place, pid).status = "rejected"
            other.commit()
        return real_hold(db, uid, address)

    monkeypatch.setattr(main, "_hold_account_address", hold)
    r = _rate(account, pid, 5)
    assert r.status_code == 404, r.text
    assert _state(pid) == (0.0, 0, [])


# ── 2. Two requests at once (hermetic interleaving) ──────────────────────────

def _request(account, place_id):
    return Request({
        "type": "http", "method": "POST",
        "path": f"/api/app/places/{place_id}/rate",
        "headers": [(b"authorization",
                     account["headers"]["Authorization"].encode())],
        "client": ("127.0.0.1", 1), "query_string": b"",
    })


def _call(db, account, place_id, rating):
    return main.rate_app_place(place_id, rating, account["email"],
                               _request(account, place_id), db)


def test_a_first_rating_saved_mid_request_is_replaced_not_a_500(monkeypatch):
    """The production interleaving on one writer: this request finds no rating
    of the account's, and before it writes, the account's other request (a
    double tap) saves one. This one must replace it, not die on the unique
    key."""
    account = _account()
    pid = _spot()
    with main.SessionLocal() as db:
        _visited(db, account["email"], account["id"], pid)

    real_owned = main._owned
    calls, other = [], []

    def owned(uid):
        # The owner columns of the new row: after the look-up, before the
        # write, in the old code and the new.
        calls.append(1)
        if len(calls) == 1:
            with main.SessionLocal() as other_db:
                other.append(_call(other_db, account, pid, 2.0).num_ratings)
        return real_owned(uid)

    monkeypatch.setattr(main, "_owned", owned)
    with main.SessionLocal() as db:
        place = _call(db, account, pid, 5.0)
        assert (place.rating, place.num_ratings) == (5.0, 1)
    monkeypatch.setattr(main, "_owned", real_owned)

    assert other == [1]
    assert _state(pid) == (5.0, 1, [5.0])


# ── Real Postgres ────────────────────────────────────────────────────────────

pg_only = pytest.mark.skipif(
    not os.getenv("GOYO_TEST_POSTGRES_URL"),
    reason="needs a throwaway Postgres in GOYO_TEST_POSTGRES_URL")


@pytest.fixture(scope="module")
def pg_engine():
    # Every wait is bounded, so a request stuck on a lock fails its test with
    # an error instead of hanging the run (and the TRUNCATE of the next one).
    engine = create_engine(
        os.environ["GOYO_TEST_POSTGRES_URL"], pool_size=20, max_overflow=10,
        pool_timeout=30,
        connect_args={"options": "-c lock_timeout=20s -c statement_timeout=60s"
                                 " -c idle_in_transaction_session_timeout=60s"})
    main.Base.metadata.create_all(engine)
    with engine.connect() as conn:
        main._run_additive_migrations(conn, False)   # the one-owner indexes
    yield engine
    engine.dispose()


@pytest.fixture
def S(pg_engine):
    with pg_engine.connect() as conn:
        conn.execute(text(
            "TRUNCATE place_ratings, place_visits, place_categories, places "
            "RESTART IDENTITY CASCADE"))
        conn.commit()
    # The CHECK constraint. Looked up rather than called outright so that, run
    # against the code before the fix, the race tests fail on the race itself.
    repair = getattr(main, "repair_place_ratings", None)
    if repair is not None:
        repair(pg_engine)
    return sessionmaker(bind=pg_engine, autoflush=False)


def _pg_account(S):
    """An account under the SAME id in main's database (which checks the token)
    and in Postgres (which the route is given). One past the larger of the two
    maxima is free in both; the sequence then moves past it."""
    email = _addr("pg")
    with main.SessionLocal() as mdb, S() as pdb:
        uid = 1 + max(mdb.query(func.max(main.User.id)).scalar() or 0,
                      pdb.query(func.max(main.User.id)).scalar() or 0)
    with main.SessionLocal() as mdb:
        u = _user_row(email, uid)
        mdb.add(u)
        mdb.commit()
        es = u.email_since
    with S() as db:
        db.add(_user_row(email, uid))
        db.commit()
        db.execute(text(
            "SELECT setval(pg_get_serial_sequence('users', 'id'), "
            "(SELECT max(id) FROM users))"))
        db.commit()
    token = main.create_session_token(email, 0, uid=uid, es=es)
    return {"email": email, "id": uid,
            "headers": {"Authorization": f"Bearer {token}"}}


def _pg_spot(S, *accounts, seed_rating=0.0, seed_count=0):
    with S() as db:
        p = _place_row(seed_rating, seed_count)
        db.add(p)
        db.commit()
        main.recalc_place_rating(db, p)
        db.commit()
        for a in accounts:
            _visited(db, a["email"], a["id"], p.id)
        return p.id


def _pg_state(S, place_id):
    with S() as db:
        return _state(place_id, db)


def _constraint_present(S):
    with S() as db:
        return db.execute(text(
            "SELECT 1 FROM pg_constraint WHERE conname = :n"),
            {"n": main.PLACE_RATING_CHECK}).first() is not None


@pg_only
def test_postgres_refuses_a_non_finite_or_out_of_range_rating(S):
    assert _constraint_present(S)
    pid = _pg_spot(S)
    for value in (math.nan, math.inf, -math.inf, 0.5, 5.5):
        with S() as db:
            with pytest.raises(IntegrityError):
                _raw_rating(db, pid, value)
            db.rollback()
    with S() as db:
        _raw_rating(db, pid, 1.0)
        _raw_rating(db, pid, 5.0)
    assert sorted(_pg_state(S, pid)[2]) == [1.0, 5.0]


@pg_only
def test_postgres_route_refuses_nan_and_infinity(S):
    account = _pg_account(S)
    pid = _pg_spot(S, account, seed_rating=4.0, seed_count=2)
    with S() as db:
        _call(db, account, pid, 4.0)
    before = _pg_state(S, pid)
    assert before == (4.0, 3, [4.0])
    for bad in (math.nan, math.inf, -math.inf, 0.99, 5.01):
        with S() as db:
            with pytest.raises(main.HTTPException) as refused:
                _call(db, account, pid, bad)
            assert refused.value.status_code == 400
        assert _pg_state(S, pid) == before


@pg_only
def test_postgres_repair_removes_nan_rows_then_adds_the_constraint(S,
                                                                   pg_engine):
    """A database from before the constraint, holding what the old route let
    through: the repair deletes those rows, recalculates the places, and only
    then adds the constraint. A second run is a no-op."""
    with pg_engine.connect() as conn:
        conn.execute(text(
            f"ALTER TABLE place_ratings DROP CONSTRAINT "
            f"IF EXISTS {main.PLACE_RATING_CHECK}"))
        conn.commit()
    assert not _constraint_present(S)
    pid = _pg_spot(S, seed_rating=4.0, seed_count=1)
    clean = _pg_spot(S)
    with S() as db:
        for value in (2.0, math.nan, math.inf, -math.inf, 0.0, 9.0):
            _raw_rating(db, pid, value)
        _raw_rating(db, clean, 3.0)
        main.recalc_place_rating(db, db.get(main.Place, pid))
        db.commit()
        assert math.isnan(db.get(main.Place, pid).rating)   # the bug itself

    report = main.repair_place_ratings(pg_engine)
    assert report["deleted"] == 5
    assert report["places"] == [pid]
    assert report["constraint"] is True
    assert _constraint_present(S)
    assert _pg_state(S, pid) == (3.0, 2, [2.0])
    assert _pg_state(S, clean)[2] == [3.0]

    again = main.repair_place_ratings(pg_engine)
    assert (again["deleted"], again["places"], again["constraint"],
            again["owner_index"]) == (0, [], True, True)


class _Pause:
    """Holds every request just after it has summed the ratings and before it
    commits, until `n` of them are there or `timeout` passes. Unserialised,
    each request sums before seeing the others' rows, which is the race; under
    the place lock only one can be there at a time, so the wait times out and
    the requests go through one after another."""

    def __init__(self, monkeypatch, n, timeout=3.0):
        self.gate = threading.Barrier(n, timeout=timeout)
        real = main.recalc_place_rating

        def recalc(db, place):
            real(db, place)
            try:
                self.gate.wait()
            except threading.BrokenBarrierError:
                pass

        monkeypatch.setattr(main, "recalc_place_rating", recalc)


def _race(S, calls):
    """Run each (account, place_id, rating) on its own connection at once.
    Returns (places returned, errors)."""
    start = threading.Barrier(len(calls), timeout=30)
    done, errors = [], []

    def run(account, pid, rating):
        db = S()
        try:
            main._current_token_version(account["email"])
            start.wait()
            place = _call(db, account, pid, rating)
            done.append((place.rating, place.num_ratings))
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)
        finally:
            db.close()

    threads = [threading.Thread(target=run, args=c, daemon=True)
               for c in calls]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=120)
    assert not any(t.is_alive() for t in threads), "a request hung"
    return done, errors


@pg_only
def test_two_accounts_rating_at_once_are_both_counted(S, monkeypatch):
    a, b = _pg_account(S), _pg_account(S)
    pid = _pg_spot(S, a, b, seed_rating=4.0, seed_count=2)
    _Pause(monkeypatch, 2)
    done, errors = _race(S, [(a, pid, 1.0), (b, pid, 5.0)])
    assert not errors, errors
    assert len(done) == 2
    # seed 4.0 x 2 + 1 + 5, over 4.
    assert _pg_state(S, pid) == (3.5, 4, [1.0, 5.0])


@pg_only
def test_a_crowd_rating_at_once_leaves_an_exact_count_and_average(S):
    """No pause: eight accounts released together, over several rounds."""
    values = [1.0, 2.0, 3.0, 4.0, 5.0, 3.5, 4.5, 2.5]
    for _ in range(4):
        accounts = [_pg_account(S) for _ in values]
        pid = _pg_spot(S, *accounts)
        done, errors = _race(S, list(zip(accounts, [pid] * len(values),
                                         values)))
        assert not errors, errors
        assert len(done) == len(values)
        assert _pg_state(S, pid) == (
            round(sum(values) / len(values), 2), len(values), sorted(values))


@pg_only
def test_one_account_s_two_first_ratings_leave_one_row_and_no_500(
        S, monkeypatch):
    a = _pg_account(S)
    pid = _pg_spot(S, a)
    _Pause(monkeypatch, 2)
    done, errors = _race(S, [(a, pid, 2.0), (a, pid, 4.0)])
    assert not errors, errors
    assert len(done) == 2
    rating, count, stored = _pg_state(S, pid)
    assert count == 1
    assert len(stored) == 1 and stored[0] in (2.0, 4.0)
    assert rating == stored[0]


@pg_only
def test_a_burst_of_first_ratings_from_one_account_leaves_one_row(S):
    for _ in range(4):
        a = _pg_account(S)
        pid = _pg_spot(S, a)
        done, errors = _race(S, [(a, pid, float(v)) for v in (1, 2, 3, 4, 5,
                                                             1, 2, 3)])
        assert not errors, errors
        assert len(done) == 8
        rating, count, stored = _pg_state(S, pid)
        assert count == 1 and len(stored) == 1 and rating == stored[0]
