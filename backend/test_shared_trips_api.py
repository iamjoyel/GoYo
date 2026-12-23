"""Sharing a trip into a chat or a group.

What these hold so far: a copy made by social/shared_trip.py is stored and read
back exactly as it was made, whatever it is written in, on the database the app
itself started. What the tables refuse is in test_groups_schema.py.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import json
import os
import sys
import uuid

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_shared_trips_api.db")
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
from social import shared_trip  # noqa: E402

NOW = "2026-12-23 10:00:00"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture
def db():
    """A session, and a database left as it was found: CI runs every file in one."""
    session = main.SessionLocal()
    yield session
    session.rollback()
    mine = [i for (i,) in session.query(main.User.id).filter(
        main.User.email.like("%@groups.test"))]
    trips = [i for (i,) in session.query(main.SharedTrip.id).filter(
        main.SharedTrip.owner_id.in_(mine))]
    session.query(main.SharedTripTarget).filter(
        main.SharedTripTarget.shared_trip_id.in_(trips)).delete()
    session.query(main.SharedTrip).filter(main.SharedTrip.id.in_(trips)).delete()
    session.query(main.User).filter(main.User.id.in_(mine)).delete()
    session.commit()
    session.close()


def _user(db):
    name = uuid.uuid4().hex
    user = main.User(user_name=name, email=f"{name}@groups.test", role="User",
                     status="Active")
    db.add(user)
    db.flush()
    return user.id


def test_a_copy_is_read_back_as_it_was_made(db):
    plan = {"days": [{"date": "2027-05-01", "legs": [
        {"kind": "spot", "name": name, "place_id": i, "lat": 57.5, "lon": -6.2}
        for i, name in enumerate(("Sgùrr Alasdair", "എടക്കൽ ഗുഹ", "🏔️ Ridge"), 1)]}]}
    copy = shared_trip.build_copy(plan, None, include_stay=False)
    trip = main.SharedTrip(
        ref=uuid.uuid4().hex, client_id="one", owner_id=_user(db), title="Skye",
        start_date=copy.start_date, end_date=copy.end_date,
        days=len(copy.plan["days"]), cover_place_id=copy.place_ids[0],
        copy_json=copy.text, created_at=NOW)
    db.add(trip)
    db.commit()
    ref = trip.ref
    db.expunge_all()

    kept = db.query(main.SharedTrip).filter(main.SharedTrip.ref == ref).one()
    assert kept.copy_json == copy.text
    assert json.loads(kept.copy_json) == {"plan": copy.plan, "payload": None}
    assert (kept.start_date, kept.end_date, kept.days, kept.cover_place_id) == (
        "2027-05-01", "2027-05-01", 1, 1)
    # A trip need not say where it goes: the app may have no name for it.
    assert kept.destination is None
