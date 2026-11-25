"""Every generated plan is recorded — as a skeleton, not as a blob.

The learning loop needs to know which places were proposed to whom and what
happened next. It does NOT need the rendered plan: that is kilobytes of JSON
whose only use is re-drawing a trip nobody saved, and it is what would
actually fill the database.

So a generated itinerary is stored as metadata plus one small row per stop,
and the bulky JSON is kept only for trips the traveller SAVED, where it
already lives in saved_itineraries. Unsaved skeletons expire; saved ones stay
as long as the trip does.
"""
import os
from datetime import datetime, timedelta

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_generated.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import pytest

import main
from retention import run_retention


def _iso(days=0):
    return (datetime.now() - timedelta(days=days)).isoformat()


_PLAN = {
    "schema_version": 2,
    "days": [
        {"day_index": 0, "legs": [
            {"kind": "stay", "name": "Base"},
            {"kind": "travel", "name": "Travel"},
            {"kind": "spot", "place_id": 11, "name": "A", "duration_minutes": 60},
            {"kind": "meal", "name": "Lunch"},
            {"kind": "spot", "place_id": 12, "name": "B", "duration_minutes": 45},
        ]},
        {"day_index": 1, "legs": [
            {"kind": "spot", "place_id": 13, "name": "C", "duration_minutes": 90},
        ]},
    ],
    "summary": {"total_distance_km": 12.5},
}


@pytest.fixture()
def db():
    session = main.SessionLocal()
    try:
        session.query(main.ItineraryItem).delete()
        session.query(main.GeneratedItinerary).delete()
        session.commit()
        # A signed-in traveller's plan is recorded against their account, so
        # the traveller has to exist (purge tests below may have removed them).
        if main._account_id(session, "gen@example.com") is None:
            session.add(main.User(user_name="gen_traveller",
                                  email="gen@example.com", password="x",
                                  role="User", status="Active"))
            session.commit()
        yield session
    finally:
        session.close()


# --------------------------------------------------------------------------
# recording
# --------------------------------------------------------------------------

def test_a_generated_plan_is_recorded_with_one_row_per_stop(db):
    record = main.record_generated_itinerary(
        db, "gen@example.com", area_name="Edinburgh", plan=_PLAN)

    assert record is not None
    items = (db.query(main.ItineraryItem)
               .filter(main.ItineraryItem.generated_itinerary_id == record.id)
               .order_by(main.ItineraryItem.day_index,
                         main.ItineraryItem.position).all())

    # only the sightseeing stops -- travel, meals and the base bookends are
    # not places anyone chose
    assert [(i.day_index, i.position, i.place_id) for i in items] == [
        (0, 0, 11), (0, 1, 12), (1, 0, 13),
    ]
    assert [i.planned_minutes for i in items] == [60, 45, 90]


def test_the_bulky_plan_json_is_not_stored_here(db):
    """What fills a database is the rendered plan, and the learning loop has
    no use for it. Saved trips keep theirs in saved_itineraries."""
    record = main.record_generated_itinerary(
        db, "gen@example.com", area_name="Edinburgh", plan=_PLAN)

    columns = {c.name for c in record.__table__.columns}
    assert not any("json" in name for name in columns), columns


def test_recording_never_breaks_the_plan_it_is_observing(db):
    """A plan is returned to the traveller whether or not we managed to
    record it."""
    assert main.record_generated_itinerary(
        db, "gen@example.com", area_name="X", plan={"days": "not a list"}) is None
    assert main.record_generated_itinerary(
        db, "gen@example.com", area_name="X", plan=None) is None


def test_an_empty_plan_is_not_recorded_as_a_trip(db):
    """An area with nothing in it produced no itinerary to learn from."""
    empty = {"schema_version": 2, "days": [{"day_index": 0, "legs": []}]}

    assert main.record_generated_itinerary(
        db, "gen@example.com", area_name="Glasgow", plan=empty) is None


# --------------------------------------------------------------------------
# retention -- unsaved skeletons expire, saved ones do not
# --------------------------------------------------------------------------

def test_an_old_unsaved_plan_is_swept_along_with_its_items(db):
    record = main.record_generated_itinerary(
        db, "gen@example.com", area_name="Edinburgh", plan=_PLAN)
    record.created_at = _iso(days=60)
    db.commit()

    run_retention(db)

    assert db.query(main.GeneratedItinerary).count() == 0
    # the children go with the parent -- an orphaned item row is worse than
    # either keeping both or deleting both
    assert db.query(main.ItineraryItem).count() == 0


def test_an_old_plan_the_traveller_SAVED_is_never_swept(db):
    record = main.record_generated_itinerary(
        db, "gen@example.com", area_name="Edinburgh", plan=_PLAN)
    record.created_at = _iso(days=400)
    record.saved_itinerary_id = 999      # they kept this trip
    db.commit()

    run_retention(db)

    assert db.query(main.GeneratedItinerary).count() == 1
    assert db.query(main.ItineraryItem).count() == 3


def test_a_recent_unsaved_plan_survives(db):
    record = main.record_generated_itinerary(
        db, "gen@example.com", area_name="Edinburgh", plan=_PLAN)
    record.created_at = _iso(days=2)
    db.commit()

    run_retention(db)

    assert db.query(main.GeneratedItinerary).count() == 1


# --------------------------------------------------------------------------
# deletion
# --------------------------------------------------------------------------

def test_deleting_an_account_takes_its_generated_plans_with_it(db):
    main.record_generated_itinerary(
        db, "gen@example.com", area_name="Edinburgh", plan=_PLAN)

    main.purge_personal_data(db, "gen@example.com", main._account_id(db, "gen@example.com"))

    assert db.query(main.GeneratedItinerary).count() == 0
    assert db.query(main.ItineraryItem).count() == 0
