"""Spec for itinerary/plan.py -- compose the whole pipeline (Task C10, RED).

This module does not implement anything; it is the executable spec that
itinerary/plan.py must satisfy. It is written and run BEFORE plan.py
exists, so collecting it currently fails on import -- that failure is the
expected "RED" state of this task.

--------------------------------------------------------------------------
Spec: itinerary/plan.py must expose

    plan_trip(requirements, place_rows, hours_by_place_id, category_minutes,
              is_inside=None, travel_fn=None, venue_fn=None,
              weather_by_date=None) -> Plan

running the full pipeline (discovery -> enrichment -> filtering -> per-day
scoring/routing/scheduling/validation/repair -> Plan assembly) end to end
over a small, hand-built fixture set -- no DB, no network, everything
injected.

This is an INTEGRATION spec: it asserts PROPERTIES of the finished Plan,
never the internal choices any one already-tested stage makes (routing's
exact clustering, scoring's exact ranking, ...) -- those stages have their
own test files. What belongs here is what only becomes true once every
stage is wired together:

    - every scheduled spot is open at its arrival time, given the hours
      fed in
    - no day exceeds its touring window or its pace limit
    - every must-see is either scheduled or explained in `unscheduled`
    - no place is ever scheduled twice across the whole plan
    - no silent losses: every place discovery hands back as a candidate
      ends up scheduled somewhere or explained in `unscheduled`
    - zero eligible places (today's production reality -- the place table
      is nearly empty) returns a valid, empty Plan, never an exception
    - determinism: the same input plans the same way twice

No test in this file touches the network, main.py, or any third-party
package -- see itinerary/types.py's module docstring for why the whole
package holds to that rule.
--------------------------------------------------------------------------
"""

from __future__ import annotations

from datetime import date

# This import is the RED failure: itinerary/plan.py does not exist yet.
from itinerary.plan import PACE_LIMITS, plan_trip
from itinerary.hours import build_weekly_hours
from itinerary.types import Area, TripRequirements


# --------------------------------------------------------------------------
# local, test-only helpers -- independent of plan.py's internals, so these
# tests exercise the public contract, not the implementation. Mirrors the
# style of test_repair.py / test_scheduling.py's own helpers.
# --------------------------------------------------------------------------

def _area():
    # Small and tight, so the fixture's clustered candidates (see
    # _big_scenario) sit comfortably inside filtering's bbox-derived max
    # detour, while "Faraway Ruins" (below) is unambiguously outside it.
    return Area(name="Testville", osm_type="relation", osm_id=1, bbox=(0.0, 0.02, 0.0, 0.02))


def _wide_area():
    # Deliberately huge relative to any coordinate used in the tests below
    # that need one -- so the distance filter is a non-issue and those
    # tests don't have to reason about exact haversine margins.
    return Area(name="Testland", osm_type="relation", osm_id=2, bbox=(0.0, 0.5, 0.0, 0.5))


def _place_row(place_id, name, lat, lon, categories, rating=4.0, num_ratings=50,
                is_paid=False, status="approved"):
    return {
        "id": place_id, "name": name, "lat": lat, "lon": lon,
        "categories": categories, "rating": rating, "num_ratings": num_ratings,
        "is_paid": is_paid, "status": status,
    }


def _always_open():
    return {"is_24_hours": True}


def _restricted_hours(opens, closes):
    """Open `opens`-`closes` every day of the week -- a real, known
    (hours_known=True) but narrow window, unlike _always_open's trivial
    case."""
    return {"weekday_rows": [
        {"weekday": wd, "opens": opens, "closes": closes, "closed": False} for wd in range(7)
    ]}


def _fake_travel_fn(from_lat, from_lon, to_lat, to_lon, mode):
    """Deterministic, synthetic travel model -- no network, no OSRM, no
    real geography. Matches test_repair.py's / test_scheduling.py's own
    fake: 1 degree of lat/lon is 100 km, and travel is a flat 30 km/h
    (minutes = distance_km * 2)."""
    del mode
    dist_km = (abs(to_lat - from_lat) + abs(to_lon - from_lon)) * 100.0
    minutes = dist_km * 2.0
    return dist_km, minutes


def _minutes(hhmm: str) -> int:
    hour, minute = hhmm.split(":")
    return int(hour) * 60 + int(minute)


def _hours_from_record(record: dict | None):
    """Rebuild the WeeklyHours a candidate would carry after enrichment,
    straight from the same raw record a test fed into hours_by_place_id --
    mirrors enrichment.py's own private _build_hours, which this test may
    not import (private to that module)."""
    record = record or {}
    return build_weekly_hours(
        weekday_rows=record.get("weekday_rows") or [],
        opening_time=record.get("opening_time"),
        closing_time=record.get("closing_time"),
        is_24_hours=bool(record.get("is_24_hours", False)),
        last_admission_minutes=record.get("last_admission_minutes"),
    )


def _big_scenario():
    """A 2-day trip over 10 discovered place rows, engineered to exercise
    every "why did this place not get scheduled" pathway at once:

        1,2,3,7  -- eligible, geographically clustered near (0.006-0.008)
                    -- more of them (4) than one day's "relaxed" pace
                    limit (3), so exactly one is left over.
        4,5,6    -- eligible, geographically clustered near (0.014-0.016)
                    -- exactly 3, so all of them fit the pace limit with
                    room to spare. 5 is the trip's must-see.
        8        -- status="pending" -- excluded at discovery (never
                    approved).
        9        -- miles outside the area -- rejected at filtering (too
                    far from the area's own bbox centre).
        10       -- on the traveller's avoid list -- excluded at
                    discovery.
    """
    area = _area()
    requirements = TripRequirements(
        area=area,
        start_date="2026-07-06",  # Monday
        end_date="2026-07-07",    # Tuesday
        day_windows=[("09:00", "18:00"), ("09:00", "18:00")],
        start_location={"name": "Hotel GoYo", "lat": 0.01, "lon": 0.01},
        end_location={},
        pace="relaxed",
        travel_mode="driving",
        budget_level="medium",
        interests=["landmark", "museum"],
        must_see_ids=[5],
        avoid_ids=[10],
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(1, "Old Cathedral", 0.006, 0.006, ["landmark"], rating=4.5, num_ratings=200),
        _place_row(2, "City Museum", 0.007, 0.007, ["museum"], rating=4.2, num_ratings=150),
        _place_row(3, "Hidden Gallery", 0.008, 0.005, ["museum"], rating=4.0, num_ratings=50),
        _place_row(4, "Riverside Park", 0.014, 0.014, ["park"], rating=4.7, num_ratings=300),
        _place_row(5, "Grand Palace", 0.015, 0.013, ["landmark"], rating=4.9, num_ratings=500),
        _place_row(6, "Sunset Tower", 0.016, 0.015, ["landmark"], rating=4.3, num_ratings=80),
        _place_row(7, "Velvet Lounge", 0.006, 0.008, ["nightlife"], rating=4.1, num_ratings=60, is_paid=True),
        _place_row(8, "Members Only Club", 0.007, 0.006, ["nightlife"], rating=3.0, num_ratings=10,
                   is_paid=True, status="pending"),
        _place_row(9, "Faraway Ruins", 5.0, 5.0, ["landmark"], rating=4.8, num_ratings=1000),
        _place_row(10, "Blocked Vault", 0.01, 0.01, ["landmark"], rating=4.0, num_ratings=20),
    ]
    hours_by_place_id = {
        1: _always_open(),
        2: _always_open(),
        3: _always_open(),
        4: _always_open(),
        5: _restricted_hours("07:00", "21:00"),  # the must-see -- real, known, generous hours
        6: _always_open(),
        7: _always_open(),
        # 8, 9, 10 never reach enrichment (excluded/rejected upstream) --
        # deliberately no hours record for them.
    }
    category_minutes = {"landmark": 60, "museum": 45, "park": 30, "nightlife": 90}
    return requirements, place_rows, hours_by_place_id, category_minutes


# --------------------------------------------------------------------------
# every scheduled spot is open at its arrival time
# --------------------------------------------------------------------------

def test_every_scheduled_spot_is_open_at_its_arrival_time():
    requirements, place_rows, hours_by_place_id, category_minutes = _big_scenario()
    plan = plan_trip(requirements, place_rows, hours_by_place_id, category_minutes, travel_fn=_fake_travel_fn)

    spot_legs_seen = 0
    for day in plan.days:
        weekday = date.fromisoformat(day.date).weekday()
        for leg in day.legs:
            if leg.kind != "spot":
                continue
            spot_legs_seen += 1
            hours = _hours_from_record(hours_by_place_id.get(leg.place_id))
            arrival_minute = _minutes(leg.arrival_hhmm)
            assert hours.is_open_at(weekday, arrival_minute), (
                f"{leg.name!r} (place_id={leg.place_id}) scheduled at {leg.arrival_hhmm} "
                f"on {day.date}, but the hours fed in say it's shut then"
            )
    assert spot_legs_seen > 0  # the property is only meaningful if something was actually scheduled


# --------------------------------------------------------------------------
# no day exceeds its window or its pace limit
# --------------------------------------------------------------------------

def test_no_day_exceeds_its_window_or_pace_limit():
    requirements, place_rows, hours_by_place_id, category_minutes = _big_scenario()
    plan = plan_trip(requirements, place_rows, hours_by_place_id, category_minutes, travel_fn=_fake_travel_fn)

    window_start_min = _minutes("09:00")
    window_end_min = _minutes("18:00")
    pace_limit = PACE_LIMITS["relaxed"]

    assert len(plan.days) == 2
    for day in plan.days:
        spot_legs = [leg for leg in day.legs if leg.kind == "spot"]
        assert len(spot_legs) <= pace_limit
        for leg in spot_legs:
            # Scoped to 'spot' legs deliberately: scheduling.build_day's
            # own closing leg (getting back to start_loc) is documented to
            # be allowed to run past the window -- see its module
            # docstring -- only the touring itself must stay inside it.
            assert _minutes(leg.arrival_hhmm) >= window_start_min
            assert _minutes(leg.departure_hhmm) <= window_end_min


# --------------------------------------------------------------------------
# every must-see is scheduled or explained
# --------------------------------------------------------------------------

def test_every_must_see_is_scheduled_or_explained_in_unscheduled():
    requirements, place_rows, hours_by_place_id, category_minutes = _big_scenario()
    plan = plan_trip(requirements, place_rows, hours_by_place_id, category_minutes, travel_fn=_fake_travel_fn)

    scheduled_ids = {leg.place_id for day in plan.days for leg in day.legs if leg.kind == "spot"}
    unscheduled_ids = {item["place_id"] for item in plan.unscheduled}

    assert requirements.must_see_ids  # sanity: the fixture actually has one
    for must_see_id in requirements.must_see_ids:
        assert must_see_id in scheduled_ids or must_see_id in unscheduled_ids


# --------------------------------------------------------------------------
# no place appears twice across the whole plan
# --------------------------------------------------------------------------

def test_no_place_is_scheduled_twice_across_the_plan():
    requirements, place_rows, hours_by_place_id, category_minutes = _big_scenario()
    plan = plan_trip(requirements, place_rows, hours_by_place_id, category_minutes, travel_fn=_fake_travel_fn)

    scheduled_ids = [leg.place_id for day in plan.days for leg in day.legs if leg.kind == "spot"]
    assert len(scheduled_ids) > 0
    assert len(scheduled_ids) == len(set(scheduled_ids))


# --------------------------------------------------------------------------
# no silent losses
# --------------------------------------------------------------------------

def test_no_silent_losses_every_discovered_place_is_accounted_for():
    requirements, place_rows, hours_by_place_id, category_minutes = _big_scenario()
    plan = plan_trip(requirements, place_rows, hours_by_place_id, category_minutes, travel_fn=_fake_travel_fn)

    all_ids = {row["id"] for row in place_rows}
    scheduled_ids = {leg.place_id for day in plan.days for leg in day.legs if leg.kind == "spot"}
    unscheduled_ids = {item["place_id"] for item in plan.unscheduled}

    # every id lands in exactly one of the two buckets -- never both, never neither
    assert scheduled_ids.isdisjoint(unscheduled_ids)
    assert scheduled_ids | unscheduled_ids == all_ids
    # and every unscheduled entry actually explains itself
    assert all(isinstance(item.get("reason"), str) and item["reason"] for item in plan.unscheduled)


# --------------------------------------------------------------------------
# zero eligible places -> a valid, empty Plan, never an exception
# --------------------------------------------------------------------------

def test_zero_eligible_places_returns_a_valid_empty_plan_not_an_exception():
    # This is the live production case today: the place table is nearly
    # empty. start_location is deliberately left at its dataclass default
    # ({}) too, so this also exercises plan.py's area-centre fallback for
    # a trip with no stated start point.
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-07",
        day_windows=[("09:00", "18:00"), ("09:00", "18:00")],
    )

    plan = plan_trip(requirements, place_rows=[], hours_by_place_id={}, category_minutes={})

    assert plan.schema_version == 2
    assert len(plan.days) == 2
    assert plan.unscheduled == []
    assert all(leg.kind != "spot" for day in plan.days for leg in day.legs)
    assert plan.summary["spots_scheduled"] == 0
    assert plan.summary["num_days"] == 2


# --------------------------------------------------------------------------
# determinism
# --------------------------------------------------------------------------

def test_plan_trip_is_deterministic():
    requirements, place_rows, hours_by_place_id, category_minutes = _big_scenario()

    plan_a = plan_trip(requirements, place_rows, hours_by_place_id, category_minutes, travel_fn=_fake_travel_fn)
    plan_b = plan_trip(requirements, place_rows, hours_by_place_id, category_minutes, travel_fn=_fake_travel_fn)

    assert plan_a == plan_b


# --------------------------------------------------------------------------
# bonus: travel_fn=None must still work (documented haversine fallback)
# --------------------------------------------------------------------------

def test_plan_trip_works_without_a_travel_fn_using_the_haversine_fallback():
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",
        travel_mode="driving",
        budget_level="medium",
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(1, "Nearby Cafe", 0.01, 0.0, ["cafe"]),
        _place_row(2, "Local Museum", 0.015, 0.01, ["museum"]),
    ]
    hours_by_place_id = {1: _always_open(), 2: _always_open()}
    category_minutes = {"cafe": 30, "museum": 45}

    # travel_fn intentionally omitted -- OSRM is unavailable to this pure package.
    plan = plan_trip(requirements, place_rows, hours_by_place_id, category_minutes)

    assert len(plan.days) == 1
    scheduled_ids = {leg.place_id for leg in plan.days[0].legs if leg.kind == "spot"}
    assert scheduled_ids == {1, 2}
    # the fallback actually computed real, non-zero travel time/distance
    assert plan.summary["total_travel_minutes"] > 0
    assert plan.summary["total_distance_km"] > 0


# --------------------------------------------------------------------------
# bonus: repair.py is actually wired in and fixes a closed_on_arrival
# conflict that scoring/routing alone would produce
# --------------------------------------------------------------------------

def test_plan_trip_invokes_repair_to_fix_a_closed_on_arrival_conflict():
    # Late Museum sits close to the start, Early Castle far -- nearest-
    # neighbour routing therefore visits Late Museum FIRST and Early
    # Castle SECOND. Early Castle only opens 09:00-10:30, so arriving
    # there second (after visiting Late Museum plus buffers) is
    # closed_on_arrival -- the same shape of scenario test_repair.py's own
    # first test constructs, but reached here through plan_trip end to end
    # instead of a hand-built `ordered` list.
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        end_location={},
        pace="relaxed",
        travel_mode="driving",
        budget_level="medium",
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(1, "Late Museum", 0.005, 0.0, ["museum"]),
        _place_row(2, "Early Castle", 0.02, 0.0, ["landmark"]),
    ]
    # Closes at 10:30, not right at the visit's edge -- generous enough
    # that once repair moves it to the FRONT of the day, the buffered
    # arrival/departure (parking, walk, queue -- see scheduling.py) still
    # lands comfortably inside opening hours, so this fixture proves
    # reorder actually FIXES the conflict rather than trading
    # closed_on_arrival for a fresh closes_before_departure.
    hours_by_place_id = {
        1: _always_open(),
        2: _restricted_hours("09:00", "10:30"),
    }
    category_minutes = {"museum": 60, "landmark": 20}

    plan = plan_trip(requirements, place_rows, hours_by_place_id, category_minutes, travel_fn=_fake_travel_fn)

    assert len(plan.days) == 1
    day = plan.days[0]
    spot_names_in_order = [leg.name for leg in day.legs if leg.kind == "spot"]

    # Both places made it -- repair fixed the conflict, it didn't just drop it.
    assert set(spot_names_in_order) == {"Late Museum", "Early Castle"}
    assert spot_names_in_order[0] == "Early Castle"  # moved to the front, per repair.py's rung 1

    assert plan.repairs, "repair.repair_day should have been invoked and logged something"
    assert any("Early Castle" in line and "moved" in line for line in plan.repairs)
    assert plan.unscheduled == []
