"""Two check-ins for the same visit must end as one visit, and both requests
must get an answer the app understands.

Owner report 2026-11-20: POST /api/app/places/{id}/visit looked for an
existing visit first and inserted afterwards. Two requests for the same
traveller and spot (a double tap on "Slide to complete", or the offline queue
retrying while a live claim is still in flight) could both pass the look-up.
The unique constraint on (user_email, place_id) kept the second visit out, so
XP was never paid twice -- but the losing request died on the
IntegrityError at commit and answered 500 for a visit that had succeeded.

The insert is now INSERT ... ON CONFLICT DO NOTHING: the database decides
which request recorded the visit, and the other gets the same 400 "You
already completed this place" a repeat claim always got, which the app's
offline queue and place sheet already read as "done".

The hermetic tests force the interleaving on SQLite. The real-concurrency test
needs a Postgres and runs only when GOYO_TEST_POSTGRES_URL points at a
throwaway database, as in CI.
"""
import itertools
import os
import threading
import uuid

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_checkin_races.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import pytest
from sqlalchemy import create_engine, func, text
from sqlalchemy.orm import sessionmaker
from starlette.requests import Request

import main

LAT, LON = 51.5007, -0.1246          # the spots under test sit around here
ALREADY = "You already completed this place"


def _email(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}@checkin.test"


@pytest.fixture(autouse=True)
def _leave_no_rows():
    # CI runs every test file against one SQLite database. SQLite reuses
    # freed ids and does not cascade here, so the link rows go by hand.
    yield
    with main.SessionLocal() as db:
        cats = [c.id for c in db.query(main.Category).filter(
            main.Category.name.like("race-%"))]
        if cats:
            db.execute(main.place_categories.delete().where(
                main.place_categories.c.category_id.in_(cats)))
        db.query(main.Place).filter(
            main.Place.place_name.like("Race spot %")).delete(
                synchronize_session=False)
        db.query(main.Category).filter(main.Category.id.in_(cats)).delete(
            synchronize_session=False)
        for model in (main.PlaceVisit, main.UserCoin):
            db.query(model).filter(
                model.user_email.like("%@checkin.test")).delete(
                    synchronize_session=False)
        db.query(main.User).filter(
            main.User.email.like("%@checkin.test")).delete(
                synchronize_session=False)
        db.commit()
    main._TOKEN_VERSIONS.clear()


def _user(email, uid=None):
    # Session tokens are checked against the users table in main's own DB,
    # whichever database the handler is then given.
    with main.SessionLocal() as db:
        u = main.User(id=uid, user_name=email.split("@")[0], email=email,
                      password="x", role="User", status="Active",
                      joined="2026-01-01")
        db.add(u)
        db.commit()
        return u.id


# places are unique on (latitude, longitude), so each spot moves a metre north
# of the last; a claim is made standing on the spot it names.
_SPOTS, _NORTH = {}, itertools.count(1)


def _place(db, points=30):
    # 30 XP is exactly two levels (10 + 20), so a double award would show in
    # the coins as well as in the XP.
    cat = main.Category(name=f"race-{uuid.uuid4().hex[:8]}",
                        icon_name="flag", points=points)
    lat = LAT + 0.00001 * next(_NORTH)
    p = main.Place(place_name=f"Race spot {uuid.uuid4().hex[:6]}",
                   latitude=lat, longitude=LON, description="x", rating=0,
                   num_ratings=0, status="approved", created_at="2026-01-01",
                   created_by="admin@goyo.com", categories=[cat])
    db.add(p)
    db.commit()
    _SPOTS[p.id] = lat
    return p.id


def _body(email, place_id):
    return main.VisitClaimSchema(user_email=email, lat=_SPOTS[place_id],
                                 lon=LON, accuracy_m=10.0)


def _request(email, place_id):
    token = main.create_session_token(email)
    return Request({
        "type": "http", "method": "POST",
        "path": f"/api/app/places/{place_id}/visit",
        "headers": [(b"authorization", f"Bearer {token}".encode())],
        "client": ("127.0.0.1", 1), "query_string": b"",
    })


def _claim(db, email, place_id):
    return main.claim_place_visit(place_id, _body(email, place_id),
                                  _request(email, place_id), db)


def _visit_rows(db, email, place_id):
    return db.query(main.PlaceVisit).filter(
        main.PlaceVisit.user_email == email,
        main.PlaceVisit.place_id == place_id).count()


# ── Hermetic (SQLite) ────────────────────────────────────────────────────────

def test_a_repeat_check_in_is_already_completed():
    email = _email("repeat")
    _user(email)
    with main.SessionLocal() as db:
        pid = _place(db)
        first = _claim(db, email, pid)
        assert first["status"] == "completed"
        assert first["points_awarded"] == 30
        with pytest.raises(main.HTTPException) as again:
            _claim(db, email, pid)
        assert again.value.status_code == 400
        assert again.value.detail == ALREADY
        assert _visit_rows(db, email, pid) == 1
        assert main.user_progress(db, email)["total_xp"] == 30


def test_a_visit_recorded_mid_request_is_already_completed(monkeypatch):
    """The production interleaving: this request finds no visit, and before
    it writes, the other request records one. It must answer 400
    'already completed', not die on the unique constraint."""
    email = _email("interleaved")
    _user(email)
    with main.SessionLocal() as db:
        pid = _place(db)

    real_points = main.place_points
    calls, other = [], []

    def place_points(place):
        # Runs after the look-up and the GPS checks, just before the insert.
        calls.append(1)
        if len(calls) == 1:
            with main.SessionLocal() as other_db:
                other.append(_claim(other_db, email, pid))
        return real_points(place)

    monkeypatch.setattr(main, "place_points", place_points)
    with main.SessionLocal() as db:
        with pytest.raises(main.HTTPException) as lost:
            _claim(db, email, pid)
    monkeypatch.setattr(main, "place_points", real_points)

    assert other[0]["status"] == "completed"
    assert lost.value.status_code == 400
    assert lost.value.detail == ALREADY
    with main.SessionLocal() as db:
        assert _visit_rows(db, email, pid) == 1
        assert main.user_progress(db, email)["total_xp"] == 30
        # And the session that lost is still usable for the next request.
        pid2 = _place(db)
        assert _claim(db, email, pid2)["status"] == "completed"


# ── Real Postgres: concurrent workers ────────────────────────────────────────

pg_only = pytest.mark.skipif(
    not os.getenv("GOYO_TEST_POSTGRES_URL"),
    reason="needs a throwaway Postgres in GOYO_TEST_POSTGRES_URL")


@pytest.fixture(scope="module")
def pg_sessions():
    engine = create_engine(os.environ["GOYO_TEST_POSTGRES_URL"],
                           pool_size=20, max_overflow=10)
    main.Base.metadata.create_all(engine)
    yield sessionmaker(bind=engine, autoflush=False)
    engine.dispose()


@pytest.fixture
def S(pg_sessions):
    with pg_sessions() as db:
        db.execute(text(
            "TRUNCATE place_visits, place_categories, places, categories, "
            "global_vault, user_coins RESTART IDENTITY CASCADE"))
        db.commit()
    return pg_sessions


def _ledger(S):
    """total_minted == vault + sum(wallets), under intact seals."""
    with S() as db:
        vaults = db.query(main.GlobalVault).all()
        assert len(vaults) == 1
        v = vaults[0]
        assert main._vault_verified(v), "vault seal broken"
        wallets = db.query(main.UserCoin).all()
        assert all(main._coin_row_verified(w) for w in wallets)
        held = (v.coins or 0) + sum(w.coins or 0 for w in wallets)
        assert (v.total_minted or 0) == held, (
            f"minted {v.total_minted} but vault+wallets hold {held}")
        return v.coins or 0, v.total_minted or 0


@pg_only
def test_simultaneous_check_ins_record_one_visit_and_pay_once(S):
    """Eight requests for one traveller and one spot, released together.
    Repeated over fresh travellers: the unguarded insert lost most rounds."""
    with S() as db:
        for _ in range(10):
            main._mint_signup_coins(db)      # 1000 coins in the vault
    rounds, n = 6, 8
    for _ in range(rounds):
        email = _email("racer")
        # The claim is written to THIS database, and a visit now belongs to an
        # account (user_id), so the traveller must exist here too -- under the
        # SAME id in both: the route takes the account from the token, whose id
        # comes from main's database. One past the larger of the two maxima is
        # free in both; the Postgres sequence then moves past it, so a later
        # insert here never draws that id again.
        with main.SessionLocal() as mdb, S() as pdb:
            uid = 1 + max(mdb.query(func.max(main.User.id)).scalar() or 0,
                          pdb.query(func.max(main.User.id)).scalar() or 0)
        _user(email, uid)
        with S() as db:
            db.add(main.User(id=uid, user_name=email.split("@")[0], email=email,
                             password="x", role="User", status="Active",
                             joined="2026-01-01"))
            db.commit()
            db.execute(text(
                "SELECT setval(pg_get_serial_sequence('users', 'id'), "
                "(SELECT max(id) FROM users))"))
            db.commit()
            pid = _place(db)
        gate = threading.Barrier(n)
        wins, refusals, errors = [], [], []

        def run():
            db = S()
            # Everything but the request itself happens before the gate, so
            # the requests start as close together as threads allow.
            body = _body(email, pid)
            req = _request(email, pid)
            main._current_token_version(email)
            try:
                gate.wait()
                wins.append(main.claim_place_visit(pid, body, req, db))
            except main.HTTPException as exc:
                refusals.append((exc.status_code, exc.detail))
            except Exception as exc:  # noqa: BLE001
                errors.append(exc)
            finally:
                db.close()

        threads = [threading.Thread(target=run) for _ in range(n)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=120)
        assert not any(t.is_alive() for t in threads), "a request hung"
        assert not errors, errors
        assert len(wins) == 1, wins
        assert wins[0]["status"] == "completed"
        assert wins[0]["points_awarded"] == 30
        assert refusals == [(400, ALREADY)] * (n - 1)

        with S() as db:
            assert _visit_rows(db, email, pid) == 1
            progress = main.user_progress(db, email)
            assert (progress["total_xp"], progress["level"]) == (30, 2)
            row = main._get_coin_row(db, email)
            assert (row.coins, row.paid_levels) == (
                2 * main.COINS_PER_LEVEL, 2)

    assert _ledger(S) == (1000 - rounds * 2 * main.COINS_PER_LEVEL, 1000)
