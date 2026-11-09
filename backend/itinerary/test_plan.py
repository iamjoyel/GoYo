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
from itinerary import composer
from itinerary.plan import _cluster_into_days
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
# day allocation -- clusters must not starve one day while another has spares
# --------------------------------------------------------------------------

def test_a_sparse_cluster_does_not_starve_its_day_while_another_has_spares():
    """A traveller who asks for a relaxed pace asks for 3 stops a day.

    Days are handed their candidates by geographic clustering, and clustering
    balances nothing -- it groups by position. On live data that produced
    2 / 5 / 2 against a chosen pace of 5, so one day finished at 1:06pm inside
    a window that ran to 6pm while perfectly good places sat unvisited.

    This is an ALLOCATION fault, not a time-filling one: the set of places the
    trip visits does not change, only which day each lands on. (Filling
    leftover TIME is expansion.py's job, and it never adds a place.)
    """
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-08",  # 3 days
        day_windows=[("09:00", "18:00")] * 3,
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",  # 3 a day -> 9 places fit exactly
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
    )
    # Nine places in three tight geographic knots of 5 / 2 / 2 -- clustering
    # alone hands day one five and starves the other two.
    place_rows = [
        _place_row(1, "A1", 0.010, 0.000, ["cafe"]),
        _place_row(2, "A2", 0.011, 0.000, ["cafe"]),
        _place_row(3, "A3", 0.012, 0.000, ["cafe"]),
        _place_row(4, "A4", 0.013, 0.000, ["cafe"]),
        _place_row(5, "A5", 0.014, 0.000, ["cafe"]),
        _place_row(6, "B1", 0.200, 0.000, ["cafe"]),
        _place_row(7, "B2", 0.201, 0.000, ["cafe"]),
        _place_row(8, "C1", 0.000, 0.200, ["cafe"]),
        _place_row(9, "C2", 0.000, 0.201, ["cafe"]),
    ]
    hours_by_place_id = {i: _always_open() for i in range(1, 10)}

    plan = plan_trip(requirements, place_rows, hours_by_place_id, {"cafe": 45},
                     travel_fn=_fake_travel_fn)

    per_day = [
        len([leg for leg in day.legs if leg.kind == "spot"]) for day in plan.days
    ]
    assert len(per_day) == 3
    # No day may sit below the chosen pace while another exceeds it.
    assert max(per_day) - min(per_day) <= 1, per_day
    # and nothing was invented or lost to make that true
    assert sum(per_day) == 9


def test_balancing_never_pushes_a_day_past_the_chosen_pace():
    """Balance is bounded by the traveller's pace, not by the window.

    "Relaxed" has to keep meaning relaxed -- moving places around to even the
    days out must never hand a day a fourth stop when the traveller asked for
    three.
    """
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-07",  # 2 days, pace 3 -> at most 6
        day_windows=[("09:00", "20:00")] * 2,
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(i, f"P{i}", 0.001 * i, 0.0, ["cafe"]) for i in range(1, 11)
    ]
    hours_by_place_id = {i: _always_open() for i in range(1, 11)}

    plan = plan_trip(requirements, place_rows, hours_by_place_id, {"cafe": 30},
                     travel_fn=_fake_travel_fn)

    for day in plan.days:
        spots = [leg for leg in day.legs if leg.kind == "spot"]
        assert len(spots) <= 3, f"day {day.day_index} got {len(spots)} stops"


# --------------------------------------------------------------------------
# expansion -- leftover time is absorbed, never backfilled with places
# --------------------------------------------------------------------------

def _spot_ids(day):
    return [leg.place_id for leg in day.legs if leg.kind == "spot"]


def _last_departure(day):
    return day.legs[-1].departure_hhmm if day.legs else None


def test_a_short_day_is_stretched_to_its_window_instead_of_finishing_at_lunchtime():
    """The reported bug: window to 18:00, trip over by 1:06pm.

    The answer is a longer, richer day at the places already chosen -- not a
    hunt for more places.
    """
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        end_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(1, "A", 0.001, 0.0, ["cafe"]),
        _place_row(2, "B", 0.002, 0.0, ["cafe"]),
    ]
    hours_by_place_id = {1: _always_open(), 2: _always_open()}

    plan = plan_trip(requirements, place_rows, hours_by_place_id, {"cafe": 45},
                     travel_fn=_fake_travel_fn)
    day = plan.days[0]

    # the same two places, in the same order -- nothing was added to fill time
    assert _spot_ids(day) == [1, 2]
    # and the day now runs to (near) its own end rather than stopping early
    assert _last_departure(day) >= "17:00", _last_departure(day)


def test_stretching_a_day_never_introduces_a_place_that_was_not_chosen():
    """The rule, asserted against a day with hours to spare and spare places
    sitting right there in the same area."""
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-06",
        day_windows=[("09:00", "20:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",  # caps the day at 3 of the 8 available
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(i, f"P{i}", 0.001 * i, 0.0, ["cafe"]) for i in range(1, 9)
    ]
    hours_by_place_id = {i: _always_open() for i in range(1, 9)}

    plan = plan_trip(requirements, place_rows, hours_by_place_id, {"cafe": 30},
                     travel_fn=_fake_travel_fn)
    day = plan.days[0]

    assert len(_spot_ids(day)) <= 3, _spot_ids(day)


def test_a_day_with_nothing_on_it_offers_free_time_not_a_detour():
    """An area with no approved spots -- the live Glasgow case."""
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        end_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
    )

    plan = plan_trip(requirements, [], {}, {}, travel_fn=_fake_travel_fn)
    day = plan.days[0]

    assert _spot_ids(day) == []
    assert any(leg.kind == "free" for leg in day.legs)


# --------------------------------------------------------------------------
# short trips -- say so rather than shipping a thin plan in silence
# --------------------------------------------------------------------------

def test_an_area_that_cannot_fill_the_dates_says_so_and_keeps_the_dates():
    """Booked five days somewhere with two days' worth of places.

    The dates the traveller chose are never quietly trimmed -- they may have
    flights. The plan says plainly how many days the area actually fills, so
    a thin trip reads as information rather than a broken app.
    """
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-10",  # 5 days
        day_windows=[("09:00", "18:00")] * 5,
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(1, "A", 0.001, 0.0, ["cafe"]),
        _place_row(2, "B", 0.002, 0.0, ["cafe"]),
    ]
    hours_by_place_id = {1: _always_open(), 2: _always_open()}

    plan = plan_trip(requirements, place_rows, hours_by_place_id, {"cafe": 45},
                     travel_fn=_fake_travel_fn)

    assert len(plan.days) == 5, "the traveller's own dates must survive"
    # In summary, NOT repairs: the app renders repairs under "Your plan was
    # adjusted", and nothing was adjusted -- the trip was always this size.
    notice = (plan.summary.get("capacity_note") or "").lower()
    assert "testland" in notice
    assert "2 days" in notice, plan.summary
    assert not any("left open" in line for line in plan.repairs)


def test_a_trip_whose_days_all_fill_says_nothing_about_it():
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-07",
        day_windows=[("09:00", "18:00")] * 2,
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(i, f"P{i}", 0.001 * i, 0.0, ["cafe"]) for i in range(1, 7)
    ]
    hours_by_place_id = {i: _always_open() for i in range(1, 7)}

    plan = plan_trip(requirements, place_rows, hours_by_place_id, {"cafe": 45},
                     travel_fn=_fake_travel_fn)

    assert "capacity_note" not in plan.summary, plan.summary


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
    # ...exactly once. Comparing SETS above hid that a place turned away by
    # two different stages was listed twice, which made the list longer than
    # the number of places that exist.
    listed = [item["place_id"] for item in plan.unscheduled]
    assert len(listed) == len(set(listed))


def test_respect_order_lists_each_skipped_place_once_not_once_per_stage():
    # respect_order drops everything outside the chosen order, and those same
    # places are still in the pool at the end and picked up a second
    # "exceeded the trip's pace limit" entry. On live data that turned 17
    # dropped places into 33 entries and made the app say "36 left out" for
    # an area holding 25 spots.
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",
        travel_mode="driving",
        must_see_ids=[1],  # only one of the four is in the chosen order
        respect_order=True,
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(1, "Chosen", 0.005, 0.0, ["cafe"]),
        _place_row(2, "Skipped A", 0.006, 0.0, ["cafe"]),
        _place_row(3, "Skipped B", 0.007, 0.0, ["cafe"]),
        _place_row(4, "Skipped C", 0.008, 0.0, ["cafe"]),
    ]
    hours_by_place_id = {i: _always_open() for i in (1, 2, 3, 4)}

    plan = plan_trip(requirements, place_rows, hours_by_place_id, {"cafe": 30},
                     travel_fn=_fake_travel_fn)

    listed = [item["place_id"] for item in plan.unscheduled]
    assert sorted(listed) == [2, 3, 4]
    # the earliest rejection is the truest one -- it says why the place never
    # reached the stage that would have turned it away again
    reasons = {item["place_id"]: item["reason"] for item in plan.unscheduled}
    assert "respect_order" in reasons[2]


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


# --------------------------------------------------------------------------
# per-day start/end locations (requirements.day_locations)
# --------------------------------------------------------------------------

def test_day_locations_override_used_for_that_day_and_others_fall_back():
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-07",
        day_windows=[("09:00", "18:00"), ("09:00", "18:00")],
        start_location={"name": "Hotel GoYo", "lat": 0.0, "lon": 0.0},
        end_location={},
        day_locations=[
            None,  # day 1 -- no override
            {
                "start": {"name": "Hotel Riverside", "lat": 0.2, "lon": 0.2},
                "end": {"name": "Airport", "lat": 0.3, "lon": 0.3},
            },
        ],
        pace="relaxed",
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
    )

    plan = plan_trip(requirements, place_rows=[], hours_by_place_id={}, category_minutes={},
                      travel_fn=_fake_travel_fn)

    assert len(plan.days) == 2
    day1, day2 = plan.days

    # Day 1 has no override -- falls back to the documented whole-trip
    # convention: starts AND ends at start_location (it isn't the trip's
    # last day, and no end_location was given).
    assert day1.legs[0].kind == "stay"
    assert (day1.legs[0].lat, day1.legs[0].lon) == (0.0, 0.0)
    assert day1.legs[-1].kind == "stay"
    assert (day1.legs[-1].lat, day1.legs[-1].lon) == (0.0, 0.0)

    # Day 2 has its own override -- used for BOTH its opening and closing
    # stay, not the trip-level start_location/end_location.
    assert day2.legs[0].kind == "stay"
    assert day2.legs[0].name == "Hotel Riverside"
    assert (day2.legs[0].lat, day2.legs[0].lon) == (0.2, 0.2)
    assert day2.legs[-1].kind == "stay"
    assert day2.legs[-1].name == "Airport"
    assert (day2.legs[-1].lat, day2.legs[-1].lon) == (0.3, 0.3)


def test_day_locations_absent_matches_omitted_field_behaviour():
    # day_locations left at its dataclass default ([]) must plan identically
    # to an equivalent, explicit list of Nones -- proving the new field is a
    # true no-op for every caller that doesn't know about it yet.
    def _requirements(day_locations=None):
        kwargs = dict(
            area=_wide_area(),
            start_date="2026-07-06",
            end_date="2026-07-06",
            day_windows=[("09:00", "18:00")],
            start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
            pace="relaxed",
            travel_mode="driving",
            include_meals=False,
            free_time_ratio=0.0,
        )
        if day_locations is not None:
            kwargs["day_locations"] = day_locations
        return TripRequirements(**kwargs)

    place_rows = [_place_row(1, "Nearby Cafe", 0.01, 0.0, ["cafe"])]
    hours_by_place_id = {1: _always_open()}
    category_minutes = {"cafe": 30}

    plan_omitted = plan_trip(_requirements(), place_rows, hours_by_place_id, category_minutes,
                              travel_fn=_fake_travel_fn)
    plan_explicit_none = plan_trip(_requirements(day_locations=[None]), place_rows, hours_by_place_id,
                                    category_minutes, travel_fn=_fake_travel_fn)

    assert plan_omitted == plan_explicit_none


# --------------------------------------------------------------------------
# respect_order -- preserves the given order when the day is feasible
# --------------------------------------------------------------------------

def test_respect_order_true_preserves_given_order_when_feasible():
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",
        travel_mode="driving",
        must_see_ids=[2, 1],  # the traveller put the FARTHER place first
        respect_order=True,
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(1, "Near Cafe", 0.005, 0.0, ["cafe"]),
        _place_row(2, "Far Museum", 0.02, 0.0, ["museum"]),
    ]
    hours_by_place_id = {1: _always_open(), 2: _always_open()}
    category_minutes = {"cafe": 30, "museum": 45}

    plan = plan_trip(requirements, place_rows, hours_by_place_id, category_minutes, travel_fn=_fake_travel_fn)

    assert len(plan.days) == 1
    spot_ids_in_order = [leg.place_id for leg in plan.days[0].legs if leg.kind == "spot"]
    # Nearest-neighbour routing would visit the near cafe (1) first --
    # respect_order must keep the traveller's own order [2, 1] instead.
    assert spot_ids_in_order == [2, 1]
    assert plan.repairs == []  # feasible as given -- nothing to repair or log


def test_respect_order_does_not_rescore_low_scoring_place_stays_in_position():
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",
        travel_mode="driving",
        interests=["museum"],
        must_see_ids=[2, 1],  # the traveller ordered the poor match FIRST
        respect_order=True,
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        # Everything scoring.py favours: near the start, high rating,
        # matches the stated interest. Under the default (non-respect_order)
        # pipeline this would score highest and be visited first.
        _place_row(1, "Star Museum", 0.002, 0.0, ["museum"], rating=4.9, num_ratings=500),
        # Everything scoring.py disfavours: far from the start, poor
        # rating, no interest match.
        _place_row(2, "Grim Warehouse", 0.05, 0.0, ["industrial"], rating=2.0, num_ratings=5),
    ]
    hours_by_place_id = {1: _always_open(), 2: _always_open()}
    category_minutes = {"museum": 45, "industrial": 30}

    plan = plan_trip(requirements, place_rows, hours_by_place_id, category_minutes, travel_fn=_fake_travel_fn)

    spot_ids_in_order = [leg.place_id for leg in plan.days[0].legs if leg.kind == "spot"]
    # The low-scoring, farther place still comes first -- exactly where the
    # traveller put it -- proving respect_order bypasses scoring.score()
    # (and routing.order_route) rather than merely tolerating a low score.
    assert spot_ids_in_order == [2, 1]


# --------------------------------------------------------------------------
# respect_order -- repair may still reorder, but must say so plainly
# --------------------------------------------------------------------------

def test_respect_order_repair_reorder_is_logged_as_an_order_change():
    # Same shape as test_plan_trip_invokes_repair_to_fix_a_closed_on_arrival_
    # conflict above, but with respect_order=True and must_see_ids spelling
    # out the traveller's own (infeasible-as-given) order: Late Museum, then
    # Early Castle. repair.py's rung 1 still has to swap them to front to
    # fix the closed_on_arrival conflict -- respect_order can't prevent
    # that, but plan_trip must say plainly that the order changed.
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        end_location={},
        pace="relaxed",
        travel_mode="driving",
        must_see_ids=[1, 2],  # traveller's order: Late Museum, then Early Castle
        respect_order=True,
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(1, "Late Museum", 0.005, 0.0, ["museum"]),
        _place_row(2, "Early Castle", 0.02, 0.0, ["landmark"]),
    ]
    hours_by_place_id = {
        1: _always_open(),
        2: _restricted_hours("09:00", "10:30"),
    }
    category_minutes = {"museum": 60, "landmark": 20}

    plan = plan_trip(requirements, place_rows, hours_by_place_id, category_minutes, travel_fn=_fake_travel_fn)

    assert len(plan.days) == 1
    spot_ids_in_order = [leg.place_id for leg in plan.days[0].legs if leg.kind == "spot"]

    assert set(spot_ids_in_order) == {1, 2}
    assert spot_ids_in_order[0] == 2  # Early Castle moved to the front by repair's rung 1

    assert plan.repairs, "repair.repair_day should have been invoked and logged something"
    assert any("moved" in line and "Early Castle" in line for line in plan.repairs)
    assert any("could not be kept as-is" in line for line in plan.repairs)
    assert plan.unscheduled == []


# --------------------------------------------------------------------------
# respect_order + day_place_ids -- an edited trip keeps its own days
# --------------------------------------------------------------------------

def _edited_trip(day_place_ids, must_see_ids, *, days=3, day_themes=None, pace="relaxed"):
    """Five close, always-open places and a trip that is being edited."""
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date=["2026-07-06", "2026-07-07", "2026-07-08"][days - 1],
        day_windows=[("09:00", "18:00")] * days,
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace=pace,
        travel_mode="driving",
        must_see_ids=must_see_ids,
        day_place_ids=day_place_ids,
        day_themes=day_themes or [],
        respect_order=True,
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [_place_row(i, f"Spot {i}", 0.001 * i, 0.0, ["cafe"]) for i in range(1, 6)]
    hours = {i: _always_open() for i in range(1, 6)}
    return plan_trip(requirements, place_rows, hours, {"cafe": 30}, travel_fn=_fake_travel_fn)


def _spots_by_day(plan):
    return [[leg.place_id for leg in day.legs if leg.kind == "spot"] for day in plan.days]


def test_day_place_ids_keeps_every_spot_on_the_day_it_was_sent_for():
    """An edit rebuilt the trip from one flat list, re-sliced into pace-sized
    days, so spots landed on days they were never on. The day assignment the
    traveller already has is the one that must come back."""
    plan = _edited_trip([[1, 2], [3, 4], [5]], [1, 2, 3, 4, 5])

    assert _spots_by_day(plan) == [[1, 2], [3, 4], [5]]


def test_removing_one_spot_leaves_every_other_spot_on_its_own_day():
    """QA A-06: swiping one spot off a trip dropped others too. Removing spot 1
    shifted every later spot one place earlier in the flat list, so the first
    spot of each later day slid onto the day before -- across town from its own
    cluster -- and was dropped for lack of time."""
    plan = _edited_trip([[2], [3, 4], [5]], [2, 3, 4, 5])

    assert _spots_by_day(plan) == [[2], [3, 4], [5]]
    # The one that was removed is the only one reported, and it says why.
    reasons = {item["place_id"]: item["reason"] for item in plan.unscheduled}
    assert set(reasons) == {1}
    assert "respect_order" in reasons[1]


def test_a_day_sent_with_more_spots_than_the_pace_allows_reports_the_rest():
    # Dropping spots onto one day tab can overfill it. The pace cap still holds,
    # and the overflow is explained rather than spilling onto the next day.
    plan = _edited_trip([[1, 2, 3, 4], []], [1, 2, 3, 4], days=2)

    assert _spots_by_day(plan) == [[1, 2, 3], []]
    reasons = {item["place_id"]: item["reason"] for item in plan.unscheduled}
    assert "pace limit" in reasons[4]


def test_a_trip_shortened_by_a_date_change_still_places_every_spot():
    """Changing the dates rebuilds from the plan on screen, so a trip cut from
    three days to two still sends three day lists. The third day's spots have
    no day left to keep; they must be redistributed as before, not dropped."""
    plan = _edited_trip([[1], [2], [3]], [1, 2, 3], days=2)

    assert sorted(p for day in _spots_by_day(plan) for p in day) == [1, 2, 3]
    assert not any(item["place_id"] in (1, 2, 3) for item in plan.unscheduled)


def test_a_shortened_trip_drops_themes_that_no_longer_describe_its_days():
    # The spots were re-sliced, so "Old Town" would now label a day holding
    # another district's places. No caption beats a wrong one.
    plan = _edited_trip([[1], [2], [3]], [1, 2, 3], days=2,
                        day_themes=["Old Town", "West End", "Leith"])

    assert [day.theme for day in plan.days] == [None, None]


def test_an_edit_keeps_the_themes_the_days_already_had():
    """respect_order skips the composer, so an edited trip lost every theme --
    "Old Town" went blank the moment one spot was removed."""
    plan = _edited_trip([[2], [3, 4], [5]], [2, 3, 4, 5],
                        day_themes=["Old Town", None, "West End"])

    assert [day.theme for day in plan.days] == ["Old Town", None, "West End"]


# --------------------------------------------------------------------------
# scored reasons reach the finished plan
# --------------------------------------------------------------------------

def test_every_scheduled_spot_carries_the_reasons_it_was_chosen_for():
    """scoring.py produces a reason list alongside every score, and the app
    shows it on the timeline ("open all afternoon", "matches your interest in
    nature"). Those reasons used to die at the boundary into scheduling:
    plan_trip kept `best.candidate` and dropped `best.reasons`, and Candidate
    has no field to carry them, so every leg reached production with
    reasons == [] and the feature was inert — confirmed against the live API
    before this test existed.
    """
    requirements, place_rows, hours_by_place_id, category_minutes = _big_scenario()
    plan = plan_trip(requirements, place_rows, hours_by_place_id, category_minutes, travel_fn=_fake_travel_fn)

    spots = [leg for day in plan.days for leg in day.legs if leg.kind == "spot"]
    assert spots, "the property is only meaningful if something was scheduled"
    for leg in spots:
        assert leg.reasons, (
            f"{leg.name!r} (place_id={leg.place_id}) was scheduled with no reasons; "
            "the timeline has nothing to explain the choice with"
        )
        assert all(isinstance(r, str) and r.strip() for r in leg.reasons)


# --------------------------------------------------------------------------
# the composition seam
# --------------------------------------------------------------------------

def test_the_planner_uses_the_deterministic_composer_when_given_none():
    """The AI is optional. With nothing configured the planner must behave
    exactly as it did before the seam existed."""
    requirements = TripRequirements(
        area=_wide_area(), start_date="2026-07-06", end_date="2026-07-07",
        day_windows=[("09:00", "18:00")] * 2,
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed", travel_mode="driving", include_meals=False,
        free_time_ratio=0.0,
    )
    rows = [_place_row(i, f"P{i}", 0.001 * i, 0.0, ["cafe"]) for i in range(1, 5)]
    hours = {i: _always_open() for i in range(1, 5)}

    default = plan_trip(requirements, rows, hours, {"cafe": 45},
                        travel_fn=_fake_travel_fn)
    explicit = plan_trip(requirements, rows, hours, {"cafe": 45},
                         travel_fn=_fake_travel_fn,
                         composer_impl=composer.DeterministicComposer(
                             _cluster_into_days))

    def spots(plan):
        return [[leg.place_id for leg in day.legs if leg.kind == "spot"]
                for day in plan.days]

    assert spots(default) == spots(explicit)


def test_a_composer_decides_the_days_but_never_the_clock():
    """The whole point of the seam: composition is delegated, timing is not.
    A composer that puts one place on each day still gets a schedule with real
    arrival times, buffers and a way home."""
    class _OnePerDay:
        def compose(self, candidates, requirements, num_days, pace_limit):
            days = [composer.ComposedDay(candidates=[c], theme=f"Day about {c.name}")
                    for c in candidates[:num_days]]
            while len(days) < num_days:
                days.append(composer.ComposedDay())
            return composer.ComposedPlan(days=days)

    requirements = TripRequirements(
        area=_wide_area(), start_date="2026-07-06", end_date="2026-07-07",
        day_windows=[("09:00", "18:00")] * 2,
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        end_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed", travel_mode="driving", include_meals=False,
        free_time_ratio=0.0,
    )
    rows = [_place_row(1, "A", 0.01, 0.0, ["cafe"]),
            _place_row(2, "B", 0.02, 0.0, ["cafe"])]
    hours = {1: _always_open(), 2: _always_open()}

    plan = plan_trip(requirements, rows, hours, {"cafe": 45},
                     travel_fn=_fake_travel_fn, composer_impl=_OnePerDay())

    assert [[leg.place_id for leg in day.legs if leg.kind == "spot"]
            for day in plan.days] == [[1], [2]]
    # ...and the engine still did its own job on top
    for day in plan.days:
        assert any(leg.kind == "travel" for leg in day.legs)
        assert all(leg.arrival_hhmm <= leg.departure_hhmm for leg in day.legs)
    # the theme the composer wrote reaches the traveller
    assert "Day about" in (plan.days[0].theme or "")
    # ...on its own field, never as a warning: the app renders warnings
    # in an amber "Notes for Day 1" card, which would frame a place name
    # as a problem.
    assert not any("Day about" in w for w in plan.days[0].warnings)


# --------------------------------------------------------------------------
# variety across days -- not two of the same thing on one day
# --------------------------------------------------------------------------

def test_two_places_of_the_same_kind_are_spread_across_days():
    """Reported from a real trip: Salisbury Crags and Arthur's Seat, both
    "Mountain peak", on the same day.

    Scoring alone cannot fix this. Those two are in the same park, so
    clustering puts them in the same day's bucket, and a day that must take
    five from a bucket of five has no choice to make. The spreading has to
    happen where the days are allocated.
    """
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06", end_date="2026-07-07",
        day_windows=[("09:00", "18:00")] * 2,
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed", travel_mode="driving", include_meals=False,
        free_time_ratio=0.0,
    )
    # Two peaks side by side (one cluster), two museums side by side (another).
    place_rows = [
        _place_row(1, "Peak A", 0.0010, 0.0, ["Mountain peak"]),
        _place_row(2, "Peak B", 0.0011, 0.0, ["Mountain peak"]),
        _place_row(3, "Museum A", 0.2000, 0.0, ["Museum"]),
        _place_row(4, "Museum B", 0.2001, 0.0, ["Museum"]),
    ]
    hours = {i: _always_open() for i in range(1, 5)}

    plan = plan_trip(requirements, place_rows, hours, {"Mountain peak": 45, "Museum": 45},
                     travel_fn=_fake_travel_fn)

    for day in plan.days:
        kinds = [name for leg in day.legs if leg.kind == "spot"
                 for name in _categories_of(place_rows, leg.place_id)]
        assert len(kinds) == len(set(kinds)), (
            f"day {day.day_index + 1} repeats a category: {kinds}")


def test_spreading_never_loses_a_place_or_exceeds_the_pace():
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06", end_date="2026-07-08",
        day_windows=[("09:00", "18:00")] * 3,
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed", travel_mode="driving", include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [_place_row(i, f"P{i}", 0.001 * i, 0.0, ["Museum"])
                  for i in range(1, 8)]
    hours = {i: _always_open() for i in range(1, 8)}

    plan = plan_trip(requirements, place_rows, hours, {"Museum": 45},
                     travel_fn=_fake_travel_fn)

    scheduled = [leg.place_id for day in plan.days
                 for leg in day.legs if leg.kind == "spot"]
    assert len(scheduled) == len(set(scheduled)), "a place cannot appear twice"
    for day in plan.days:
        assert len([l for l in day.legs if l.kind == "spot"]) <= 3


def _categories_of(rows, place_id):
    for row in rows:
        if row["id"] == place_id:
            return row["categories"]
    return []


def test_a_day_whose_bucket_is_exactly_full_trades_rather_than_shrinks():
    """The real Edinburgh case. Two of the three day-buckets held exactly as
    many candidates as the pace allowed, so every one was taken and no amount
    of scoring could avoid the repetition -- Salisbury Crags and Arthur's Seat
    both landed on one day because they sit in the same park.

    Moving the duplicate out alone would cost that day a stop. Trading keeps
    both days the same size.
    """
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06", end_date="2026-07-07",
        day_windows=[("09:00", "18:00")] * 2,
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed", travel_mode="driving", include_meals=False,
        free_time_ratio=0.0,
    )
    # Two tight clusters of exactly three -- one all peaks bar a park, the
    # other varied. Pace is 3, so every candidate in each bucket is used.
    #
    # The clusters sit ~2 km apart, which is the real shape of this problem:
    # Holyrood and Edinburgh's centre are about that far apart. A trade is
    # only allowed within a day's own footprint (see _VARIETY_MAX_REACH),
    # because dragging a stop in from across the city costs the day more
    # driving than the variety is worth.
    place_rows = [
        _place_row(1, "Peak A", 0.0010, 0.0, ["Mountain peak"]),
        _place_row(2, "Peak B", 0.0011, 0.0, ["Mountain peak"]),
        _place_row(3, "Park A", 0.0012, 0.0, ["Park"]),
        _place_row(4, "Museum A", 0.0190, 0.0, ["Museum"]),
        _place_row(5, "Castle A", 0.0191, 0.0, ["Castle"]),
        _place_row(6, "Church A", 0.0192, 0.0, ["Church"]),
    ]
    hours = {i: _always_open() for i in range(1, 7)}

    plan = plan_trip(
        requirements, place_rows, hours,
        {n: 45 for n in ("Mountain peak", "Park", "Museum", "Castle", "Church")},
        travel_fn=_fake_travel_fn)

    for day in plan.days:
        names = [n for leg in day.legs if leg.kind == "spot"
                 for n in _categories_of(place_rows, leg.place_id)]
        assert len(names) == len(set(names)), (
            f"day {day.day_index + 1} still repeats: {names}")

    # ...and the trade did not cost anyone a stop.
    per_day = [len([l for l in d.legs if l.kind == "spot"]) for d in plan.days]
    assert min(per_day) >= 2, per_day


def test_a_longer_trip_gets_a_bigger_variety_budget():
    """The swap budget was a flat 6, tuned on a three-day trip. A six-day
    trip has twice as many days to keep varied, ran out of swaps, and left
    one day holding four photo spots on live Edinburgh data."""
    from itinerary.plan import _variety_move_budget

    assert _variety_move_budget(3) == 6, "three-day behaviour must not change"
    assert _variety_move_budget(6) > _variety_move_budget(3)
    assert _variety_move_budget(1) >= 6, "a floor, so short trips still get swaps"


def test_a_category_that_is_everywhere_is_levelled_not_left_bunched():
    """Eleven of Edinburgh's thirty-three places are photo spots, so on a
    six-day trip every day already had one -- no destination was ever free
    of the category, no move qualified, and one day kept four of them.
    Moving to a day that merely has FEWER still levels the trip out.
    """
    requirements = TripRequirements(
        area=_wide_area(), start_date="2026-07-06", end_date="2026-07-08",
        day_windows=[("09:00", "18:00")] * 3,
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="balanced", travel_mode="driving", include_meals=False,
        free_time_ratio=0.0,
    )
    # Six photo spots and three anchors, close together: every day will have
    # a photo spot whatever happens, so the only question is the spread.
    rows = [_place_row(i, f"Photo {i}", 0.001 * i, 0.0, ["Photo spot"])
            for i in range(1, 7)]
    rows += [_place_row(6 + i, f"Other {i}", 0.001 * (6 + i), 0.0, [f"Kind{i}"])
             for i in range(1, 4)]
    hours = {r["id"]: _always_open() for r in rows}

    plan = plan_trip(requirements, rows, hours,
                     {n: 45 for r in rows for n in r["categories"]},
                     travel_fn=_fake_travel_fn)

    per_day = [
        len([l for l in d.legs if l.kind == "spot"
             and "Photo spot" in _categories_of(rows, l.place_id)])
        for d in plan.days
    ]
    assert max(per_day) - min(per_day) <= 1, per_day


def test_a_day_that_needed_repairing_still_fills_its_window():
    """Production, Edinburgh, 3 days: day 1 finished at 13:31 inside an
    09:00-18:00 window while its untouched neighbours ran to 18:00. The only
    thing different about it was that it had been repaired.

    repair.py rebuilds a day from its stops' BASELINE lengths, so it discards
    the expansion that had already been applied -- and nothing put it back.
    One place closing early therefore emptied the whole afternoon.
    """
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        end_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(1, "Closes early", 0.001, 0.0, ["cafe"]),
        _place_row(2, "Open all day", 0.002, 0.0, ["cafe"]),
    ]
    # Place 1 shuts at 10:30, so stretching it triggers a hard violation and
    # sends the day through repair -- the exact shape of the live failure.
    hours_by_place_id = {1: _restricted_hours("09:00", "10:30"), 2: _always_open()}

    plan = plan_trip(requirements, place_rows, hours_by_place_id, {"cafe": 45},
                     travel_fn=_fake_travel_fn)
    day = plan.days[0]

    # Whatever repair decided to keep, the day still uses its afternoon...
    assert _last_departure(day) >= "16:00", (
        f"repaired day finished at {_last_departure(day)}")
    # ...and it did NOT go looking for another place to fill the time.
    assert set(_spot_ids(day)) <= {1, 2}


def test_a_stops_ceiling_stops_at_closing_time_not_at_tomorrows_opening():
    """The ceiling is the contiguous run of open minutes from arrival.

    Asking an hours object how many minutes are open in the next 24 hours
    counts TOMORROW's opening hours too, so a place shutting at 10:30 was
    handed a ceiling well past its own closing time and expansion stretched
    straight through it.
    """
    from itinerary.plan import _closing_ceilings
    from itinerary.types import Day, Leg

    hours = _hours_from_record(_restricted_hours("09:00", "10:30"))
    day = Day(day_index=0, date="2026-07-06", legs=[
        Leg(kind="spot", place_id=1, name="Closes early", lat=0.0, lon=0.0,
            arrival_hhmm="09:25", departure_hhmm="10:10", duration_minutes=45),
    ])

    # 09:25 -> 10:30 is 65 minutes, and not one minute more.
    assert _closing_ceilings(day, 0, {1: hours}) == {1: 65}

    # A place with no hours on record gets no ceiling at all rather than a
    # ceiling of zero -- unknown hours must never read as "shut".
    assert _closing_ceilings(day, 0, {}) == {}
    assert _closing_ceilings(day, 0, None) == {}


def test_time_a_day_cannot_absorb_is_offered_as_free_time_not_left_silent():
    """When every stop is boxed in by its own closing time, the day cannot be
    stretched at all -- and it used to just stop, leaving a window running to
    18:00 apparently ending at 11:20 for no stated reason.

    The rule is that surplus goes to longer visits, then breaks, then meals,
    then FLEXIBLE TIME -- never to another location. Naming the leftover is
    the last step of that, not an optional flourish.
    """
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        end_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(1, "A", 0.001, 0.0, ["cafe"]),
        _place_row(2, "B", 0.002, 0.0, ["cafe"]),
    ]
    # Both shut before noon, so neither can take another minute.
    hours_by_place_id = {1: _restricted_hours("09:00", "10:30"),
                         2: _restricted_hours("09:00", "11:30")}

    plan = plan_trip(requirements, place_rows, hours_by_place_id, {"cafe": 45},
                     travel_fn=_fake_travel_fn)
    day = plan.days[0]

    free = [leg for leg in day.legs if leg.kind == "free"]
    assert free, "a day that cannot fill its window must say so"
    assert free[0].duration_minutes > 0
    # ...and it still did not go looking for another place to fill the time.
    assert set(_spot_ids(day)) <= {1, 2}


def test_a_repaired_day_keeps_its_district_name():
    """repair.py rebuilds a day and carries day_index and weather across, but
    theme was not on that list -- so the one day that needed repairing was
    also the one day that lost its name. In the live 3-day Edinburgh plan it
    was the only day reporting no district while its neighbours were named.
    """
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        end_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
    )
    place_rows = [
        _place_row(1, "Shuts at noon", 0.001, 0.0, ["cafe"]),
        _place_row(2, "Open all day", 0.002, 0.0, ["cafe"]),
    ]
    hours_by_place_id = {1: _restricted_hours("09:00", "09:30"), 2: _always_open()}

    class NamingComposer:
        """Names every day, so a lost name is unambiguous."""
        def compose(self, candidates, requirements, num_days, pace_limit):
            from itinerary import composer as c
            return c.ComposedPlan(days=[
                c.ComposedDay(candidates=list(candidates), theme="Old Town")
            ])

    plan = plan_trip(requirements, place_rows, hours_by_place_id, {"cafe": 45},
                     travel_fn=_fake_travel_fn, composer_impl=NamingComposer())

    assert plan.days[0].theme == "Old Town", (
        f"district name lost, repairs were: {plan.repairs}")


def test_the_trip_total_matches_the_distances_on_the_cards():
    """The summary said "15.3 km" for a trip whose four travel cards read
    5.2 + 4.7 + 3.2 + 6.9 = 20.0 km -- a total the traveller could not reach
    by adding up anything on their own screen.

    The cards show the ROAD distance travel_fn measured; the summary was
    re-deriving a straight-line haversine, so the two differed by the whole
    road-versus-crow-flies ratio (17.4 km of legs summarised as 11.2 km on
    live data).
    """
    from itinerary.plan import _day_totals
    from itinerary.types import Day, Leg

    day = Day(day_index=0, date="2026-07-06", legs=[
        Leg(kind="travel", name="Travel to A", lat=0.05, lon=0.0,
            arrival_hhmm="09:00", departure_hhmm="09:10",
            duration_minutes=10, distance_km=5.2),
        Leg(kind="spot", place_id=1, name="A", lat=0.05, lon=0.0,
            arrival_hhmm="09:10", departure_hhmm="10:10", duration_minutes=60),
        Leg(kind="travel", name="Travel to B", lat=0.10, lon=0.0,
            arrival_hhmm="10:10", departure_hhmm="10:22",
            duration_minutes=12, distance_km=4.7),
        Leg(kind="spot", place_id=2, name="B", lat=0.10, lon=0.0,
            arrival_hhmm="10:22", departure_hhmm="11:22", duration_minutes=60),
    ])

    spots, distance_km, travel_minutes = _day_totals(day)
    assert spots == 2
    assert travel_minutes == 22
    assert round(distance_km, 1) == 9.9      # 5.2 + 4.7, exactly the cards

    # A leg with no measured distance still contributes an honest estimate
    # rather than silently counting as zero.
    day.legs[2].distance_km = None
    _, fallback_km, _ = _day_totals(day)
    assert fallback_km > 5.2


def test_no_ascii_double_dash_reaches_the_traveller():
    """The app joins a place to its reason with an em-dash, so a dropped
    must-see rendered on the device as "Scott Monument — not selected for any
    day -- exceeded the trip's pace limit": two different dashes doing the
    same job in one sentence. "--" is this package's comment style and must
    not leak into anything read on screen.
    """
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06",
        end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        end_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed",
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
        must_see_ids=[1, 2, 3],
    )
    place_rows = [
        _place_row(1, "A", 0.001, 0.0, ["cafe"]),
        _place_row(2, "B", 0.002, 0.0, ["cafe"]),
        _place_row(3, "C", 0.003, 0.0, ["cafe"]),
    ]
    hours = {1: _restricted_hours("09:00", "09:20"), 2: _always_open(),
             3: _always_open()}

    plan = plan_trip(requirements, place_rows, hours, {"cafe": 45},
                     travel_fn=_fake_travel_fn)

    read_on_screen = [
        *plan.repairs,
        *[u["reason"] for u in plan.unscheduled],
        *[w for day in plan.days for w in day.warnings],
        *[leg.note or "" for day in plan.days for leg in day.legs],
    ]
    offenders = [text for text in read_on_screen if " -- " in text]
    assert not offenders, offenders


def test_the_trip_start_card_says_where_not_the_whole_address():
    """The start and return cards read "City of Edinburgh, Alba / Scotl..." --
    Nominatim's administrative path, truncated mid-word, where the traveller
    expects a place name.

    The verbose form is right for the SEARCH list, which has to tell
    "Livingston, West Lothian" from "Livingston, Texas"; it is wrong as the
    label at the top and bottom of a day.
    """
    from itinerary.plan import _display_area_name

    assert _display_area_name(
        "City of Edinburgh, Alba / Scotland, United Kingdom") == "City of Edinburgh"
    # Nominatim puts the English side of a bilingual pair second.
    assert _display_area_name("Alba / Scotland") == "Scotland"
    # A name that is already short is left exactly as it is.
    assert _display_area_name("Edinburgh") == "Edinburgh"
    # Nothing usable in, nothing invented out.
    assert _display_area_name("") == ""
    assert _display_area_name(None) is None


def test_a_round_trip_return_is_not_labelled_start():
    """With no end location the trip returns to where it started -- the same
    place, but not the same label. Aliasing the two made the return card read
    "City of Edinburgh (start)", and sharing one dict between two roles let a
    mutation through either surprise the other.
    """
    from itinerary.plan import _resolve_locations
    from itinerary.types import Area

    requirements = TripRequirements(
        area=Area(name="City of Edinburgh, Alba / Scotland",
                  osm_type="relation", osm_id=1, bbox=(0.0, 1.0, 0.0, 1.0)),
        start_date="2026-07-06", end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
    )
    start_loc, end_loc = _resolve_locations(requirements, (0.5, 0.5))

    assert start_loc["name"] == "City of Edinburgh (start)"
    assert end_loc["name"] == "City of Edinburgh (end)"
    # Same place...
    assert (end_loc["lat"], end_loc["lon"]) == (start_loc["lat"], start_loc["lon"])
    # ...but not the same object.
    assert end_loc is not start_loc


def _origin_requirements(centre=None, start_location=None):
    return TripRequirements(
        area=Area(name="Testland", osm_type="relation", osm_id=2,
                  bbox=(0.0, 0.5, 0.0, 0.5), centre=centre),
        start_date="2026-07-06",
        end_date="2026-07-07",
        day_windows=[("09:00", "18:00"), ("09:00", "18:00")],
        start_location=start_location or {},
        end_location={},
        pace="relaxed",
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
    )


def _stay_points(plan):
    return [((day.legs[0].lat, day.legs[0].lon), (day.legs[-1].lat, day.legs[-1].lon))
            for day in plan.days]


def test_a_trip_with_no_start_location_starts_and_ends_at_the_area_centre():
    """Every Quick Build trip for Edinburgh started and ended in Colinton, 7 km
    out, because with no start location the day fell back to the area's bbox
    midpoint. The client now sends the geocoder's own point for the area, and
    that is where an unanchored day begins and ends."""
    plan = plan_trip(_origin_requirements(centre=(0.1, 0.1)), place_rows=[],
                     hours_by_place_id={}, category_minutes={}, travel_fn=_fake_travel_fn)

    assert len(plan.days) == 2
    for day in plan.days:
        assert day.legs[0].kind == "stay" and day.legs[-1].kind == "stay"
    assert _stay_points(plan) == [((0.1, 0.1), (0.1, 0.1))] * 2


def test_with_no_centre_the_day_still_starts_at_the_bbox_midpoint():
    # An older client sends no centre; it gets exactly what it always got.
    plan = plan_trip(_origin_requirements(), place_rows=[],
                     hours_by_place_id={}, category_minutes={}, travel_fn=_fake_travel_fn)

    assert _stay_points(plan) == [((0.25, 0.25), (0.25, 0.25))] * 2


def test_an_explicit_start_location_still_beats_the_area_centre():
    # A typed address or a point picked on the map is the traveller's own
    # answer, and must keep winning over any default.
    plan = plan_trip(
        _origin_requirements(centre=(0.1, 0.1),
                             start_location={"name": "Hotel", "lat": 0.3, "lon": 0.3}),
        place_rows=[], hours_by_place_id={}, category_minutes={}, travel_fn=_fake_travel_fn)

    assert _stay_points(plan) == [((0.3, 0.3), (0.3, 0.3))] * 2


def test_the_area_centre_never_moves_the_filtering_centre():
    """Only the trip's origin moves. Filtering keeps measuring detours from the
    bbox midpoint with the bbox's own radius, so which places a trip may use is
    unchanged by the fix."""
    from itinerary.plan import _area_centre_and_max_detour_km

    without = _origin_requirements().area
    with_centre = _origin_requirements(centre=(0.1, 0.1)).area

    assert _area_centre_and_max_detour_km(with_centre) == _area_centre_and_max_detour_km(without)


def test_every_place_the_traveller_asked_for_survives_selection():
    """Three saved spots sharing one category produced a trip with ONE of them
    on it and two places nobody asked for in their place.

    Scoring has TWO variety mechanisms and both had to be taught this: the
    repeat-category penalty, and the weighted `uniqueness` factor. Exempting
    only the first left the outcome unchanged, because uniqueness is
    re-evaluated after every pick -- so this test drives the whole selection
    loop rather than a single score, which is what the scoring-level test
    could not catch.
    """
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06", end_date="2026-07-06",
        day_windows=[("09:00", "18:00")],
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        end_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed", travel_mode="driving",
        include_meals=False, free_time_ratio=0.0,
        mode="quick", must_see_ids=[1, 2, 3],
    )
    place_rows = [
        _place_row(1, "Asked A", 0.001, 0.0, ["Photo spot"]),
        _place_row(2, "Asked B", 0.002, 0.0, ["Photo spot"]),
        _place_row(3, "Asked C", 0.003, 0.0, ["Photo spot"]),
        # Better rated, different categories -- exactly what used to win.
        _place_row(4, "Unasked 1", 0.004, 0.0, ["Tourist attraction"], rating=4.9),
        _place_row(5, "Unasked 2", 0.005, 0.0, ["Castle"], rating=4.8),
    ]
    hours = {i: _always_open() for i in range(1, 6)}

    plan = plan_trip(requirements, place_rows, hours,
                     {"Photo spot": 60, "Tourist attraction": 60, "Castle": 60},
                     travel_fn=_fake_travel_fn)

    scheduled = set(_spot_ids(plan.days[0]))
    assert {1, 2, 3} <= scheduled, (
        f"dropped a place the traveller asked for: scheduled {sorted(scheduled)}")


def test_a_requested_place_beats_a_better_scoring_one_nobody_asked_for():
    """On live data three saved spots produced a trip with ONE of them on it,
    even after both variety mechanisms were taught about must-sees: in quick
    mode the must_see weight is 0.04, so a requested place still lost to a
    closer, better-rated one it had never been asked to beat.

    A named place is a constraint, not a scoring bonus. Requests are taken
    first, ranked among themselves; everything else competes for what is left.
    """
    from itinerary.plan import _select_day_candidates
    from itinerary import scoring
    from itinerary.types import Candidate, TripRequirements, Area

    def candidate(place_id, rating):
        return Candidate(place_id=place_id, name=f"P{place_id}", lat=0.0, lon=0.0,
                         category_names=["Photo spot"], rating=rating, num_ratings=500)

    requirements = TripRequirements(
        area=Area(name="T", osm_type="relation", osm_id=1, bbox=(0.0, 1.0, 0.0, 1.0)),
        start_date="2026-07-01", end_date="2026-07-01",
        day_windows=[("09:00", "18:00")],
        must_see_ids=[1, 2], mode="quick",
    )
    context = scoring.ScoreContext(
        date="2026-07-01", weekday=2, window=("09:00", "18:00"),
        origin=(0.0, 0.0), chosen=[])

    # The two requested places are the WORST rated in the pool.
    pool = [candidate(1, 3.0), candidate(2, 3.0),
            candidate(3, 5.0), candidate(4, 5.0), candidate(5, 5.0)]
    _select_day_candidates(pool, requirements, context, pace_limit=3)

    chosen = [c.place_id for c in context.chosen]
    assert {1, 2} <= set(chosen), f"a requested place was dropped: {chosen}"
    # The last slot still goes to the best of the rest.
    assert len(chosen) == 3


def test_a_discovered_place_is_not_reported_as_left_out():
    """The device showed "57 left out" where GoYo has 25 Edinburgh places and
    8 were scheduled -- the honest number is 17.

    The knowledge layer adds up to 40 discovered candidates to the pool, and
    every one not scheduled landed in `unscheduled`. They were never offered
    to the traveller, so they were never left out; only places GoYo actually
    has can be.
    """
    from itinerary.plan import _dedupe_unscheduled

    entries = [
        {"place_id": 7, "reason": "no time left"},
        {"place_id": -3, "reason": "not selected for any day"},
        {"place_id": 9, "reason": "no time left"},
        {"place_id": -11, "reason": "not selected for any day"},
    ]
    kept = _dedupe_unscheduled(entries)

    assert [e["place_id"] for e in kept] == [7, 9]


def test_a_discovered_place_is_left_out_of_the_whole_plans_count():
    """The same rule, through the real pipeline, so a saved plan and the map
    agree with the summary card."""
    requirements = TripRequirements(
        area=_wide_area(),
        start_date="2026-07-06", end_date="2026-07-06",
        day_windows=[("09:00", "10:00")],   # room for one stop at most
        start_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        end_location={"name": "Hotel", "lat": 0.0, "lon": 0.0},
        pace="relaxed", travel_mode="driving",
        include_meals=False, free_time_ratio=0.0, mode="quick",
    )
    place_rows = [
        _place_row(1, "Curated", 0.001, 0.0, ["cafe"]),
        _place_row(2, "Also curated", 0.002, 0.0, ["cafe"]),
        # A discovered candidate, exactly as knowledge_pipeline shapes one.
        _place_row(-5, "Discovered", 0.003, 0.0, ["cafe"]),
    ]
    hours = {1: _always_open(), 2: _always_open(), -5: _always_open()}

    plan = plan_trip(requirements, place_rows, hours, {"cafe": 45},
                     travel_fn=_fake_travel_fn)

    reported = [u["place_id"] for u in plan.unscheduled]
    assert all(pid > 0 for pid in reported), reported


def test_a_saved_spot_in_a_crowded_day_is_not_lost_to_a_filler_elsewhere():
    """Six saved spots over three days kept only five, while three places
    nobody asked for were scheduled.

    Selection happens per DAY, from that day's geographic bucket. A saved spot
    clustered into a day that is already at its pace limit loses, even though
    another day is filling its spare slot with an optional place. Taking
    requests first only helps WITHIN a bucket; this is about which bucket a
    request lands in.
    """
    from itinerary.plan import _cluster_into_days
    from itinerary.types import Candidate

    def candidate(place_id, lat):
        return Candidate(place_id=place_id, name=f"P{place_id}", lat=lat, lon=0.0,
                         category_names=["Museum"], rating=4.0, num_ratings=50)

    # Four requests bunched together, two optional places far away: clustering
    # puts the four in one day and leaves the others a bucket with room.
    kept = [candidate(1, 0.001), candidate(2, 0.002), candidate(3, 0.003),
            candidate(4, 0.004), candidate(5, 5.0), candidate(6, 5.001)]
    buckets = _cluster_into_days(kept, 2, pace_limit=3, must_see_ids=[1, 2, 3, 4])

    placed = {c.place_id for bucket in buckets for c in bucket[:3]}
    assert {1, 2, 3, 4} <= placed, (
        f"a saved spot was left out of every day: {[[c.place_id for c in b] for b in buckets]}")


# --------------------------------------------------------------------------
# travel needs, end to end: a stated need changes the plan wherever the data
# allows, and the plan says plainly which needs it could not check
# --------------------------------------------------------------------------

def _needs_plan(travel_mode="driving", mobility_needs=(), dietary_needs=()):
    """One day, two spots 2 km apart, a lunch, and two places to eat near
    every stop: the nearest has no tags, a slightly further one is tagged
    vegan, halal and step-free."""
    rows = [
        _place_row(1, "Old Gate", 0.010, 0.010, ["Castle"]),
        _place_row(2, "Long Garden", 0.030, 0.010, ["Park"]),
    ]
    hours = {1: _always_open(), 2: _always_open()}

    def venue_fn(lat, lon):
        return [
            {"name": "Nearest Grill", "lat": lat + 0.0001, "lon": lon, "kind": "restaurant",
             "cuisine": None, "wheelchair": None, "diet": {}},
            {"name": "Open Table", "lat": lat + 0.0004, "lon": lon, "kind": "restaurant",
             "cuisine": None, "wheelchair": "yes",
             "diet": {"vegan": "yes", "halal": "yes"}},
        ]

    def travel_fn(from_lat, from_lon, to_lat, to_lon, mode):
        dist_km = (abs(to_lat - from_lat) + abs(to_lon - from_lon)) * 100.0
        return dist_km, dist_km * (12.0 if mode == "walking" else 3.0)

    requirements = TripRequirements(
        area=_wide_area(), start_date="2026-07-01", end_date="2026-07-01",
        day_windows=[("09:00", "17:00")], start_location={"lat": 0.010, "lon": 0.0},
        travel_mode=travel_mode, include_meals=True, pace="relaxed",
        mobility_needs=list(mobility_needs), dietary_needs=list(dietary_needs),
    )
    return plan_trip(requirements, rows, hours, {"Castle": 120, "Park": 120},
                     travel_fn=travel_fn, venue_fn=venue_fn)


def _meal_names(plan):
    return [leg.name for day in plan.days for leg in day.legs if leg.kind == "meal"]


def _needs_summary(plan):
    return {entry["need"]: entry for entry in plan.summary.get("needs", [])}


def test_a_plan_without_needs_has_no_needs_summary():
    assert "needs" not in _needs_plan().summary


def test_each_diet_or_access_need_changes_where_the_plan_eats():
    baseline = _meal_names(_needs_plan())
    assert baseline and all(name == "Nearest Grill" for name in baseline)
    for kwargs in ({"dietary_needs": ["vegan"]}, {"dietary_needs": ["halal"]},
                   {"mobility_needs": ["wheelchair accessible"]}):
        with_need = _meal_names(_needs_plan(**kwargs))
        assert with_need != baseline, kwargs
        assert all(name == "Open Table" for name in with_need), kwargs


def test_no_long_walks_changes_a_walking_plan():
    def modes(plan):
        return [leg.mode for day in plan.days for leg in day.legs if leg.kind == "travel"]
    without = modes(_needs_plan(travel_mode="walking"))
    capped = modes(_needs_plan(travel_mode="walking", mobility_needs=["no long walks"]))
    assert "transit" not in without
    assert "transit" in capped
    assert _needs_summary(_needs_plan(travel_mode="walking", mobility_needs=["no long walks"])
                          )["no long walks"]["status"] == "applied"


def test_wheelchair_is_flagged_because_goyo_spots_carry_no_access_data():
    plan = _needs_plan(mobility_needs=["wheelchair accessible"])
    spots = [leg for day in plan.days for leg in day.legs if leg.kind == "spot"]
    assert spots and all(leg.unverified_needs == ["wheelchair accessible"] for leg in spots)
    entry = _needs_summary(plan)["wheelchair accessible"]
    assert entry["status"] != "verified"
    assert entry["note"]


def test_a_confirmed_diet_is_verified_and_an_uncheckable_one_is_named():
    plan = _needs_plan(dietary_needs=["vegan", "no seafood"])
    summary = _needs_summary(plan)
    assert summary["vegan"]["status"] == "verified"
    assert summary["no seafood"]["status"] == "not_verified"


def test_a_diet_nothing_nearby_confirms_is_flagged_not_claimed():
    plan = _needs_plan(dietary_needs=["kosher"])
    meals = [leg for day in plan.days for leg in day.legs if leg.kind == "meal"]
    assert meals and all("kosher" in leg.unverified_needs for leg in meals)
    assert _needs_summary(plan)["kosher"]["status"] == "not_verified"
