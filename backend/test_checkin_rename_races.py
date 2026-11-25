"""A check-in racing a rename of the traveller's address.

Security report 2026-11-25: claim_place_visit writes the visit with a Core
INSERT (ON CONFLICT DO NOTHING, iamjoyel/GoYo#95), and a Core statement never
passes through the flush, so _guard_address_writes -- the shared address lock
and the "has it moved?" check every ORM write naming an address gets -- never
saw it. A check-in that read the account just before a rename could land just
after it, and the visit kept the address the account had let go of.

The only acceptable outcomes:
  * the visit commits before the rename, and the rename moves it; or
  * a retryable conflict (409), and no row names the released address.
And a visit that did commit is answered from its account, not from an address
that may have moved since.

The hermetic tests force the interleavings SQLite can show. The lock itself
needs a Postgres: those tests run only when GOYO_TEST_POSTGRES_URL points at a
throwaway database, as in CI.
"""
import itertools
import os
import threading
import time
import uuid

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_checkin_rename_races.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import pytest
from sqlalchemy import create_engine, event, func, text
from sqlalchemy.orm import sessionmaker
from starlette.requests import Request

import main

LAT, LON = 48.8584, 2.2945           # the spots under test sit around here
DOMAIN = "@renamerace.test"


def _addr(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}{DOMAIN}"


@pytest.fixture(autouse=True)
def _leave_no_rows(monkeypatch):
    monkeypatch.setattr(main, "run_scheduled_maintenance", lambda *a, **k: {})
    yield
    # CI runs every test file against one SQLite database. SQLite reuses
    # freed place ids and does not cascade here, so the link rows go by hand.
    with main.SessionLocal() as db:
        cats = [c.id for c in db.query(main.Category).filter(
            main.Category.name.like("renamerace-%"))]
        if cats:
            db.execute(main.place_categories.delete().where(
                main.place_categories.c.category_id.in_(cats)))
        db.query(main.Place).filter(
            main.Place.place_name.like("Rename race %")).delete(
                synchronize_session=False)
        db.query(main.Category).filter(main.Category.id.in_(cats)).delete(
            synchronize_session=False)
        for model in (main.PlaceVisit, main.UserCoin):
            db.query(model).filter(
                model.user_email.like("%" + DOMAIN)).delete(
                    synchronize_session=False)
        db.query(main.AddressEvent).filter(
            main.AddressEvent.address.like("%" + DOMAIN)).delete(
                synchronize_session=False)
        db.query(main.User).filter(
            main.User.email.like("%" + DOMAIN)).delete(
                synchronize_session=False)
        db.commit()
    main._TOKEN_VERSIONS.clear()


def _user(factory, email, uid=None):
    with factory() as db:
        u = main.User(id=uid, user_name=email.split("@")[0], email=email,
                      password="x", role="User", status="Active",
                      joined="Nov 01, 2026")
        db.add(u)
        db.commit()
        return u.id


# places are unique on (latitude, longitude), so each spot moves a metre north
# of the last; a claim is made standing on the spot it names.
_SPOTS, _NORTH = {}, itertools.count(1)


def _place(factory, points=30):
    with factory() as db:
        cat = main.Category(name=f"renamerace-{uuid.uuid4().hex[:8]}",
                            icon_name="flag", points=points)
        lat = LAT + 0.00001 * next(_NORTH)
        p = main.Place(place_name=f"Rename race {uuid.uuid4().hex[:6]}",
                       latitude=lat, longitude=LON, description="x", rating=0,
                       num_ratings=0, status="approved", created_at="2026-01-01",
                       created_by="admin@goyo.com", categories=[cat])
        db.add(p)
        db.commit()
        _SPOTS[p.id] = lat
        return p.id


def _claim(db, email, place_id):
    # Session tokens are checked against main's own database, whichever
    # database the handler is then given.
    token = main.create_session_token(email)
    request = Request({
        "type": "http", "method": "POST",
        "path": f"/api/app/places/{place_id}/visit",
        "headers": [(b"authorization", f"Bearer {token}".encode())],
        "client": ("127.0.0.1", 1), "query_string": b"",
    })
    body = main.VisitClaimSchema(user_email=email, lat=_SPOTS[place_id],
                                 lon=LON, accuracy_m=10.0)
    return main.claim_place_visit(place_id, body, request, db)


def _outcome(db, email, place_id):
    try:
        return _claim(db, email, place_id)
    except main.HTTPException as exc:
        return (exc.status_code, exc.detail)


def _rename(db, user_id, old, new):
    """What the confirm routes do around _move_account_email: the addresses
    first (exclusive), then the account row."""
    user = db.query(main.User).filter(main.User.id == user_id).one()
    main._move_account_email(db, user, old, new)
    user = (db.query(main.User).filter(main.User.id == user_id)
            .with_for_update().one())
    user.email = new
    db.commit()


def _visits(factory, uid):
    with factory() as db:
        return [(v.user_email, v.user_id) for v in db.query(main.PlaceVisit)
                .filter(main.PlaceVisit.user_id == uid)]


def _naming(factory, address):
    with factory() as db:
        return db.query(main.PlaceVisit).filter(
            func.lower(main.PlaceVisit.user_email) == address).count()


RETRY = (409, "Please try again in a moment.")


# ── Hermetic (SQLite) ────────────────────────────────────────────────────────

def test_a_rename_between_the_look_up_and_the_write_is_a_retry(monkeypatch):
    """The check-in has read the account; the rename commits; then the
    check-in writes. It must write nothing and ask for a retry."""
    old, new = _addr("old"), _addr("new")
    uid = _user(main.SessionLocal, old)
    pid = _place(main.SessionLocal)
    real_points = main.place_points

    def place_points(place):
        # Runs after the look-ups and the GPS checks, just before the write.
        with main.SessionLocal() as other:
            _rename(other, uid, old, new)
        return real_points(place)

    monkeypatch.setattr(main, "place_points", place_points)
    with main.SessionLocal() as db:
        got = _outcome(db, old, pid)
    monkeypatch.setattr(main, "place_points", real_points)

    assert _naming(main.SessionLocal, old) == 0, "a visit kept the released address"
    assert _visits(main.SessionLocal, uid) == []
    assert got == RETRY


@pytest.mark.parametrize("wallet", [True, False], ids=["wallet", "first-wallet"])
def test_a_rename_just_after_the_visit_commits_still_answers_the_account(wallet):
    """The visit committed and the rename moved it. The progress in the answer
    is the account's, not a 401 for an address that no longer has one, nor a
    409 from a first wallet written under the released address."""
    old, new = _addr("old"), _addr("new")
    uid = _user(main.SessionLocal, old)
    pid = _place(main.SessionLocal)
    if wallet:
        with main.SessionLocal() as db:
            main._get_coin_row(db, old)    # the wallet the first /progress made
    renamed = []

    def after_commit(session):
        if not renamed:
            renamed.append(1)
            with main.SessionLocal() as other:
                _rename(other, uid, old, new)

    with main.SessionLocal() as db:
        event.listen(db, "after_commit", after_commit)
        got = _outcome(db, old, pid)

    assert renamed
    assert _visits(main.SessionLocal, uid) == [(new, uid)]
    assert isinstance(got, dict), got
    assert got["status"] == "completed"
    assert (got["total_xp"], got["completed_count"]) == (30, 1)
    assert got["completed_place_ids"] == [pid]
    with main.SessionLocal() as db:
        assert [w.user_email for w in db.query(main.UserCoin).filter(
            main.UserCoin.user_id == uid)] == [new]


# ── Real Postgres: two connections, explicit order ──────────────────────────

pg_only = pytest.mark.skipif(
    not os.getenv("GOYO_TEST_POSTGRES_URL"),
    reason="needs a throwaway Postgres in GOYO_TEST_POSTGRES_URL")


@pytest.fixture(scope="module")
def pg_sessions():
    engine = create_engine(os.environ["GOYO_TEST_POSTGRES_URL"],
                           pool_size=20, max_overflow=10)
    main.Base.metadata.create_all(engine)
    with engine.connect() as conn:
        main._run_additive_migrations(conn, False)   # the one-owner indexes
    factory = sessionmaker(bind=engine, autoflush=False)
    # The same two listeners production's SessionLocal carries.
    event.listen(factory, "after_begin", main._session_opened)
    event.listen(factory, "before_flush", main._guard_address_writes)
    yield factory
    engine.dispose()


@pytest.fixture
def S(pg_sessions):
    with pg_sessions() as db:
        db.execute(text(
            "TRUNCATE place_visits, place_categories, places, categories, "
            "global_vault, user_coins, address_events, ownership_reviews, "
            "connect_master_keys, users RESTART IDENTITY CASCADE"))
        db.commit()
    return pg_sessions


def _pg_traveller(S, old):
    """The account in the test database, and in main's own for its token --
    under ONE id: the route takes the account from the token, whose id comes
    from main's database. One past the larger of the two maxima is free in
    both; the Postgres sequence then moves past it."""
    with main.SessionLocal() as mdb, S() as pdb:
        uid = 1 + max(mdb.query(func.max(main.User.id)).scalar() or 0,
                      pdb.query(func.max(main.User.id)).scalar() or 0)
    _user(main.SessionLocal, old, uid)
    _user(S, old, uid)
    with S() as db:
        db.execute(text(
            "SELECT setval(pg_get_serial_sequence('users', 'id'), "
            "(SELECT max(id) FROM users))"))
        db.commit()
    with S() as db:
        main._get_coin_row(db, old)        # the wallet the first /progress made
    return uid


@pg_only
def test_a_check_in_in_flight_holds_the_rename_and_is_moved_with_it(S):
    """The check-in has written its visit and not yet committed when the
    rename starts. The rename must wait for it, then move it."""
    old, new = _addr("old"), _addr("new")
    uid = _pg_traveller(S, old)
    pid = _place(S)
    done, errors, waited = threading.Event(), [], []

    def rename():
        try:
            with S() as db:
                _rename(db, uid, old, new)
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)
        finally:
            done.set()

    renamer = threading.Thread(target=rename)

    def before_commit(session):
        if not waited:                     # the visit's own commit
            renamer.start()
            waited.append(not done.wait(1.5))

    db = S()
    try:
        event.listen(db, "before_commit", before_commit)
        got = _outcome(db, old, pid)
    finally:
        db.close()
    if waited:                             # started only if the visit got to its commit
        renamer.join(timeout=60)

    assert waited, f"the check-in never reached its commit: {got}"
    assert done.is_set() and not errors, errors
    assert _naming(S, old) == 0, "a visit kept the released address"
    assert _visits(S, uid) == [(new, uid)]
    assert waited == [True], "the rename did not wait for the check-in"
    assert isinstance(got, dict), got
    assert (got["status"], got["total_xp"]) == ("completed", 30)


@pg_only
def test_a_rename_that_commits_after_the_look_up_makes_the_check_in_retry(S, monkeypatch):
    """The check-in has read the account; the rename commits from another
    connection; then the check-in reaches its write."""
    old, new = _addr("old"), _addr("new")
    uid = _pg_traveller(S, old)
    pid = _place(S)
    real_points = main.place_points
    renamed = []

    def place_points(place):
        # Runs after the look-ups and the GPS checks, just before the write.
        if not renamed:
            renamed.append(1)
            with S() as other:
                _rename(other, uid, old, new)
        return real_points(place)

    monkeypatch.setattr(main, "place_points", place_points)
    db = S()
    try:
        got = _outcome(db, old, pid)
    finally:
        db.close()
    monkeypatch.setattr(main, "place_points", real_points)

    assert renamed
    assert _naming(S, old) == 0, "a visit kept the released address"
    assert _visits(S, uid) == []
    assert got == RETRY


@pg_only
def test_a_check_in_arriving_while_the_rename_holds_its_locks_retries(S):
    """The rename has swept the rows and holds the address, not yet
    committed, when the check-in arrives. The check-in must wait for it, then
    see the address gone and write nothing."""
    old, new = _addr("old"), _addr("new")
    uid = _pg_traveller(S, old)
    pid = _place(S)
    holding, errors, seen_waiting = threading.Event(), [], []

    def before_commit(session):
        holding.set()
        # Commit only once the check-in is queued behind this rename's
        # address lock, so the order is the one this test is about.
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            with S() as probe:
                if probe.execute(text(
                        "SELECT count(*) FROM pg_locks "
                        "WHERE locktype = 'advisory' AND NOT granted")).scalar():
                    seen_waiting.append(1)
                    return
            threading.Event().wait(0.05)

    def rename():
        db = S()
        try:
            event.listen(db, "before_commit", before_commit)
            _rename(db, uid, old, new)
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)
            holding.set()
        finally:
            db.close()

    renamer = threading.Thread(target=rename)
    renamer.start()
    assert holding.wait(30), "the rename never reached its commit"
    db = S()
    try:
        got = _outcome(db, old, pid)
    finally:
        db.close()
    renamer.join(timeout=60)

    assert not errors, errors
    assert _naming(S, old) == 0, "a visit kept the released address"
    assert _visits(S, uid) == []
    assert got == RETRY
    assert seen_waiting, "the check-in never waited for the rename's address lock"
