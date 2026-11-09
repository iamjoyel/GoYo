"""Spec for itinerary/scheduling.py -- turn an ordered day into a real
timeline (Task C7, RED).

This module does not implement anything; it is the executable spec that
itinerary/scheduling.py must satisfy. It is written and run BEFORE
scheduling.py exists, so collecting it currently fails on import -- that
failure is the expected "RED" state of this task.

--------------------------------------------------------------------------
Spec: itinerary/scheduling.py must expose

    build_day(date, weekday, window, start_loc, end_loc, ordered,
              requirements, travel_fn, venue_fn=None) -> Day

    date / weekday: the day's ISO date and 0=Monday..6=Sunday index (same
        convention as hours.py and scoring.py).

    window: (start_hhmm, end_hhmm) -- the touring window for this day.

    start_loc / end_loc: {"name", "lat", "lon"} dicts. end_loc=None means
        the day ends wherever the last stop is -- no closing leg.

    ordered: list[Candidate] (itinerary/types.py), already in VISITING
        ORDER (routing.py's job, not this module's) -- scheduling.py only
        walks the list and turns it into a timed-out Day.

    requirements: TripRequirements -- supplies travel_mode, include_meals
        and free_time_ratio for this build.

    travel_fn(from_lat, from_lon, to_lat, to_lon, mode) -> (distance_km,
        minutes) -- INJECTED. Real travel time comes from OSRM in main.py,
        which this package may not import, so every test below supplies a
        deterministic, synthetic travel_fn. No network, no OSRM, no real
        geography anywhere in this file.

    venue_fn(lat, lon) -> list[dict], optional -- INJECTED, shaped like
        osm_venues.find_food_venues()'s output
        ({"name", "lat", "lon", "kind", "cuisine"}). None means "don't
        look anything up"; an empty/None result must never raise, only
        fall back to a generic meal leg.

Behavioural contract under test:

  - Every Leg's own arrival <= departure, and each leg starts no earlier
    than the previous leg's departure (times only ever move forward).
  - A 'spot' leg's arrival equals the travel leg right before it (its
    departure + duration) plus the SUM of the spot leg's own buffers dict
    -- and that buffers dict always carries exactly the four named keys
    "traffic", "parking", "walk", "queue" (minutes, itemised, never one
    opaque total).
  - The "traffic" buffer is bigger for an otherwise-identical rush-hour
    departure than a midday one.
  - The "queue" buffer is bigger for an otherwise-identical candidate with
    far more num_ratings.
  - When requirements.include_meals is False, no 'meal' leg ever appears.
    When it's True, lunch is inserted when the window covers midday, and
    dinner only when the window reaches the evening.
  - A meal leg uses the nearest venue_fn() result (name + its own
    coordinates) when one is available, and a generic fallback leg
    otherwise -- never raises regardless of what venue_fn returns.
  - When requirements.free_time_ratio > 0, a single trailing 'free' leg
    reserves that fraction of the window.
  - A day that cannot fit every candidate in `ordered` before the window
    ends stops adding stops (rather than skipping ahead to a later one)
    and reports every candidate it couldn't fit via Day.warnings, never
    silently dropping them.
  - end_loc=None ends the day at the last stop; end_loc={...} appends a
    closing 'stay' leg there.
  - ordered=[] still returns a valid Day (just the opening stay leg),
    never an exception.

No test in this file touches the network, main.py, or any third-party
package -- see itinerary/types.py's module docstring for why the whole
package holds to that rule.
--------------------------------------------------------------------------
"""

from __future__ import annotations

import pytest

# This import is the RED failure: itinerary/scheduling.py does not exist yet.
from itinerary import needs
from itinerary.scheduling import build_day
from itinerary.types import Area, Candidate, Day, TripRequirements

MONDAY, TUESDAY, WEDNESDAY, THURSDAY, FRIDAY, SATURDAY, SUNDAY = range(7)


# --------------------------------------------------------------------------
# local, test-only helpers -- independent of scheduling.py's internals, so
# these tests exercise the public contract, not the implementation.
# --------------------------------------------------------------------------

def _area():
    return Area(name="Testland", osm_type="relation", osm_id=1, bbox=(0.0, 1.0, 0.0, 1.0))


def _requirements(**overrides):
    defaults = dict(
        area=_area(),
        start_date="2026-07-01",
        end_date="2026-07-01",
        travel_mode="driving",
        include_meals=False,
        free_time_ratio=0.0,
    )
    defaults.update(overrides)
    return TripRequirements(**defaults)


def _candidate(place_id=1, name=None, lat=0.02, lon=0.0, num_ratings=0, visit_minutes=60):
    return Candidate(
        place_id=place_id,
        name=name or f"Place {place_id}",
        lat=lat,
        lon=lon,
        num_ratings=num_ratings,
        visit_minutes=visit_minutes,
    )


def _start_loc(lat=0.0, lon=0.0, name="Hotel GoYo"):
    return {"name": name, "lat": lat, "lon": lon}


def _fake_travel_fn(from_lat, from_lon, to_lat, to_lon, mode):
    """Deterministic, synthetic travel model -- no network, no OSRM, no
    real geography. Treats 1 degree of lat/lon as 100 km and the trip as a
    flat 30 km/h, so minutes = distance_km * 2. `mode` is accepted but
    unused -- these tests only need travel_fn's numbers to be predictable,
    not mode-aware."""
    dist_km = (abs(to_lat - from_lat) + abs(to_lon - from_lon)) * 100.0
    minutes = dist_km * 2.0
    return dist_km, minutes


def _parse_hhmm(value: str) -> int:
    hour, minute = value.split(":")
    return int(hour) * 60 + int(minute)


# --------------------------------------------------------------------------
# timeline shape: monotonic times, arrival = travel + buffers
# --------------------------------------------------------------------------

def test_times_advance_monotonically_and_spot_arrival_matches_travel_plus_buffers():
    ordered = [
        _candidate(place_id=1, lat=0.05, lon=0.0, num_ratings=10, visit_minutes=60),
        _candidate(place_id=2, lat=0.10, lon=0.0, num_ratings=10, visit_minutes=45),
        _candidate(place_id=3, lat=0.15, lon=0.0, num_ratings=10, visit_minutes=30),
    ]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "20:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=_requirements(), travel_fn=_fake_travel_fn, venue_fn=None,
    )

    prev_departure = None
    for leg in day.legs:
        arrival = _parse_hhmm(leg.arrival_hhmm)
        departure = _parse_hhmm(leg.departure_hhmm)
        assert arrival <= departure
        if prev_departure is not None:
            assert arrival >= prev_departure
        prev_departure = departure

    # every travel leg is immediately followed by the spot it leads to, and
    # that spot's arrival is exactly travel-leg-departure + travel minutes
    # + the sum of its own itemised buffers -- no hidden slack anywhere.
    found_pair = False
    for i, leg in enumerate(day.legs):
        if leg.kind != "travel":
            continue
        spot_leg = day.legs[i + 1]
        assert spot_leg.kind == "spot"
        assert set(spot_leg.buffers.keys()) == {"traffic", "parking", "walk", "queue"}
        # "previous departure" is the leg BEFORE this travel leg -- which
        # ended at the same instant this travel leg began, i.e. this
        # travel leg's own arrival_hhmm.
        expected_arrival = (
            _parse_hhmm(leg.arrival_hhmm) + leg.duration_minutes + sum(spot_leg.buffers.values())
        )
        assert _parse_hhmm(spot_leg.arrival_hhmm) == expected_arrival
        found_pair = True
    assert found_pair


def test_travel_legs_carry_the_distance_as_a_number_not_only_as_prose():
    """The app draws "5.5 km * 10 min drive" on every travel card.

    The distance was only ever written into `note` as prose, so the card had
    nothing to read and printed the duration alone -- and a hardcoded word
    where the distance should have been. A number the client can format is
    the fix; the note keeps its own wording.
    """
    ordered = [
        _candidate(place_id=1, lat=0.05, lon=0.0, num_ratings=10, visit_minutes=60),
        _candidate(place_id=2, lat=0.10, lon=0.0, num_ratings=10, visit_minutes=45),
    ]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "20:00"),
        start_loc=_start_loc(), end_loc=_start_loc(), ordered=ordered,
        requirements=_requirements(), travel_fn=_fake_travel_fn, venue_fn=None,
    )

    travel_legs = [leg for leg in day.legs if leg.kind == "travel"]
    assert travel_legs, "expected travel legs to compare against"
    for leg in travel_legs:
        assert leg.distance_km is not None
        assert leg.distance_km > 0
        # the number and the prose must agree -- they come from one figure
        assert f"{leg.distance_km:.1f} km" in (leg.note or "")

    # a non-travel leg has no distance of its own to report
    for leg in day.legs:
        if leg.kind != "travel":
            assert leg.distance_km is None


def test_stay_leg_opens_the_day_at_the_start_location():
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "18:00"),
        start_loc=_start_loc(lat=1.0, lon=2.0, name="Base Camp"), end_loc=None,
        ordered=[], requirements=_requirements(), travel_fn=_fake_travel_fn,
    )
    opening = day.legs[0]
    assert opening.kind == "stay"
    assert opening.name == "Base Camp"
    assert opening.lat == pytest.approx(1.0)
    assert opening.lon == pytest.approx(2.0)
    assert opening.duration_minutes == 0
    assert _parse_hhmm(opening.arrival_hhmm) == 9 * 60


# --------------------------------------------------------------------------
# traffic buffer
# --------------------------------------------------------------------------

def test_rush_hour_departure_costs_more_traffic_buffer_than_midday():
    candidate = _candidate(place_id=1, lat=0.05, lon=0.0, num_ratings=10, visit_minutes=30)

    rush_day = build_day(
        date="2026-07-01", weekday=MONDAY, window=("08:00", "20:00"),
        start_loc=_start_loc(), end_loc=None, ordered=[candidate],
        requirements=_requirements(), travel_fn=_fake_travel_fn,
    )
    midday_day = build_day(
        date="2026-07-01", weekday=MONDAY, window=("12:00", "20:00"),
        start_loc=_start_loc(), end_loc=None, ordered=[candidate],
        requirements=_requirements(), travel_fn=_fake_travel_fn,
    )

    rush_spot = next(leg for leg in rush_day.legs if leg.kind == "spot")
    midday_spot = next(leg for leg in midday_day.legs if leg.kind == "spot")
    assert rush_spot.buffers["traffic"] > midday_spot.buffers["traffic"]


# --------------------------------------------------------------------------
# queue buffer
# --------------------------------------------------------------------------

def test_queue_buffer_scales_with_num_ratings():
    quiet = _candidate(place_id=1, lat=0.05, lon=0.0, num_ratings=0, visit_minutes=30)
    popular = _candidate(place_id=2, lat=0.05, lon=0.0, num_ratings=5000, visit_minutes=30)

    quiet_day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "20:00"),
        start_loc=_start_loc(), end_loc=None, ordered=[quiet],
        requirements=_requirements(), travel_fn=_fake_travel_fn,
    )
    popular_day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "20:00"),
        start_loc=_start_loc(), end_loc=None, ordered=[popular],
        requirements=_requirements(), travel_fn=_fake_travel_fn,
    )

    quiet_spot = next(leg for leg in quiet_day.legs if leg.kind == "spot")
    popular_spot = next(leg for leg in popular_day.legs if leg.kind == "spot")
    assert quiet_spot.buffers["queue"] == 0
    assert popular_spot.buffers["queue"] > quiet_spot.buffers["queue"]


# --------------------------------------------------------------------------
# meals
# --------------------------------------------------------------------------

def test_meals_skipped_entirely_when_not_requested():
    ordered = [_candidate(place_id=i, lat=0.02 * i, lon=0.0, visit_minutes=90) for i in range(1, 6)]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "20:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=_requirements(include_meals=False), travel_fn=_fake_travel_fn,
    )
    assert not any(leg.kind == "meal" for leg in day.legs)


def test_lunch_inserted_but_dinner_skipped_when_window_ends_before_the_evening():
    ordered = [_candidate(place_id=i, lat=0.02 * i, lon=0.0, visit_minutes=90) for i in range(1, 6)]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "18:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=_requirements(include_meals=True), travel_fn=_fake_travel_fn,
    )
    meal_legs = [leg for leg in day.legs if leg.kind == "meal"]
    assert any("lunch" in leg.name.lower() for leg in meal_legs)
    assert not any("dinner" in leg.name.lower() for leg in meal_legs)


def test_dinner_inserted_when_the_window_reaches_the_evening():
    ordered = [_candidate(place_id=i, lat=0.02 * i, lon=0.0, visit_minutes=90) for i in range(1, 8)]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "21:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=_requirements(include_meals=True), travel_fn=_fake_travel_fn,
    )
    meal_legs = [leg for leg in day.legs if leg.kind == "meal"]
    assert any("lunch" in leg.name.lower() for leg in meal_legs)
    assert any("dinner" in leg.name.lower() for leg in meal_legs)


def test_real_venue_used_when_venue_fn_supplies_one():
    ordered = [_candidate(place_id=1, lat=0.02, lon=0.0, visit_minutes=180)]
    venue = {"name": "Cafe Testino", "lat": 0.021, "lon": 0.001, "kind": "cafe", "cuisine": None}

    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "15:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=_requirements(include_meals=True), travel_fn=_fake_travel_fn,
        venue_fn=lambda lat, lon: [venue],
    )
    meal_leg = next(leg for leg in day.legs if leg.kind == "meal")
    assert meal_leg.name == "Cafe Testino"
    assert meal_leg.lat == pytest.approx(0.021)
    assert meal_leg.lon == pytest.approx(0.001)


@pytest.mark.parametrize("venue_fn", [None, lambda lat, lon: []])
def test_generic_meal_fallback_when_venue_fn_is_none_or_empty(venue_fn):
    ordered = [_candidate(place_id=1, lat=0.02, lon=0.0, visit_minutes=180)]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "15:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=_requirements(include_meals=True), travel_fn=_fake_travel_fn,
        venue_fn=venue_fn,
    )
    meal_leg = next(leg for leg in day.legs if leg.kind == "meal")
    assert meal_leg.name == "Lunch break"


def test_venue_fn_that_raises_still_falls_back_instead_of_crashing_the_build():
    def _angry_venue_fn(lat, lon):
        raise RuntimeError("Overpass is down")

    ordered = [_candidate(place_id=1, lat=0.02, lon=0.0, visit_minutes=180)]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "15:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=_requirements(include_meals=True), travel_fn=_fake_travel_fn,
        venue_fn=_angry_venue_fn,
    )
    meal_leg = next(leg for leg in day.legs if leg.kind == "meal")
    assert meal_leg.name == "Lunch break"


# --------------------------------------------------------------------------
# free time
# --------------------------------------------------------------------------

def test_free_time_ratio_reserves_a_proportional_trailing_block():
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "18:00"),
        start_loc=_start_loc(), end_loc=None, ordered=[],
        requirements=_requirements(free_time_ratio=0.2), travel_fn=_fake_travel_fn,
    )
    free_legs = [leg for leg in day.legs if leg.kind == "free"]
    assert len(free_legs) == 1
    free_leg = free_legs[0]
    assert free_leg.duration_minutes == round((18 * 60 - 9 * 60) * 0.2)
    assert day.legs[-1] is free_leg
    assert _parse_hhmm(free_leg.arrival_hhmm) == 9 * 60


def test_no_free_leg_when_free_time_ratio_is_zero():
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "18:00"),
        start_loc=_start_loc(), end_loc=None, ordered=[],
        requirements=_requirements(free_time_ratio=0.0), travel_fn=_fake_travel_fn,
    )
    assert not any(leg.kind == "free" for leg in day.legs)


# --------------------------------------------------------------------------
# day capacity / leftovers
# --------------------------------------------------------------------------

def test_day_that_cannot_fit_everything_stops_cleanly_and_reports_leftovers():
    ordered = [
        _candidate(place_id=1, name="First Stop", lat=0.02, lon=0.0, visit_minutes=300),
        _candidate(place_id=2, name="Second Stop", lat=0.04, lon=0.0, visit_minutes=300),
        _candidate(place_id=3, name="Third Stop", lat=0.06, lon=0.0, visit_minutes=300),
    ]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "18:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=_requirements(), travel_fn=_fake_travel_fn,
    )

    spot_legs = [leg for leg in day.legs if leg.kind == "spot"]
    assert 0 < len(spot_legs) < len(ordered)

    scheduled_ids = {leg.place_id for leg in spot_legs}
    dropped = [c for c in ordered if c.place_id not in scheduled_ids]
    assert dropped

    # The day says once that it was full. It does NOT name each dropped place
    # -- those are recorded in the PLAN's `unscheduled` list with their own
    # reasons (see test_plan.py's no-silent-losses test), and repeating them
    # here put three near-identical sentences, quoting database ids, on the
    # trip screen of a real device.
    assert day.warnings
    full = [w for w in day.warnings if "wouldn't fit" in w]
    assert len(full) == 1, day.warnings
    assert str(len(dropped)) in full[0]
    for candidate in dropped:
        assert candidate.name not in full[0]


def test_leftovers_stop_at_the_first_stop_that_does_not_fit_rather_than_skipping_ahead():
    # A closer, quick third stop would technically fit on its own, but the
    # day must not skip over the second stop to reach it -- ordered is
    # already a route, not a bag of independent candidates.
    ordered = [
        _candidate(place_id=1, name="Fits", lat=0.02, lon=0.0, visit_minutes=300),
        _candidate(place_id=2, name="Too Big", lat=0.04, lon=0.0, visit_minutes=300),
        _candidate(place_id=3, name="Would Fit Alone", lat=0.041, lon=0.0, visit_minutes=5),
    ]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "18:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=_requirements(), travel_fn=_fake_travel_fn,
    )
    spot_legs = [leg for leg in day.legs if leg.kind == "spot"]
    assert [leg.place_id for leg in spot_legs] == [1]


# --------------------------------------------------------------------------
# end_loc closing leg
# --------------------------------------------------------------------------

def test_end_loc_produces_a_closing_stay_leg():
    ordered = [_candidate(place_id=1, lat=0.02, lon=0.0, visit_minutes=60)]
    end = {"name": "Hotel Finale", "lat": 0.05, "lon": 0.01}
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "20:00"),
        start_loc=_start_loc(), end_loc=end, ordered=ordered,
        requirements=_requirements(), travel_fn=_fake_travel_fn,
    )
    last_leg = day.legs[-1]
    assert last_leg.kind == "stay"
    assert last_leg.name == "Hotel Finale"
    assert last_leg.lat == pytest.approx(0.05)
    assert last_leg.lon == pytest.approx(0.01)
    assert last_leg.duration_minutes == 0
    assert day.legs[-2].kind == "travel"


def test_no_closing_stay_leg_when_end_loc_is_none():
    ordered = [_candidate(place_id=1, lat=0.02, lon=0.0, visit_minutes=60)]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "20:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=_requirements(), travel_fn=_fake_travel_fn,
    )
    assert day.legs[-1].kind == "spot"


# --------------------------------------------------------------------------
# degenerate input
# --------------------------------------------------------------------------

def test_empty_ordered_list_yields_a_valid_minimal_day():
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "18:00"),
        start_loc=_start_loc(), end_loc=None, ordered=[],
        requirements=_requirements(), travel_fn=_fake_travel_fn,
    )
    assert isinstance(day, Day)
    assert day.date == "2026-07-01"
    assert len(day.legs) == 1
    assert day.legs[0].kind == "stay"
    assert day.warnings == []


# ── Added after Stage C review found meals overrunning the window ────────────

def test_a_meal_never_runs_past_the_end_of_the_day():
    """A meal was committed as a fixed 45 minutes whenever it STARTED before
    the window closed, so a window ending at 18:10 produced a dinner running
    to 18:45. Meal legs carry no place_id, so repair.py skips them entirely —
    the day shipped with an unrepaired hard violation and nothing in the plan
    saying so. A meal now fits inside the day or is not served at all.
    """
    day = build_day(
        date="2026-07-01", weekday=2, window=("09:00", "18:10"),
        start_loc={"name": "Base", "lat": 0.0, "lon": 0.0},
        end_loc=None, ordered=[], requirements=_requirements(include_meals=True),
        travel_fn=_fake_travel_fn, venue_fn=None,
    )

    end_min = 18 * 60 + 10
    for leg in day.legs:
        if leg.kind == "meal":
            hh, mm = leg.departure_hhmm.split(":")
            assert int(hh) * 60 + int(mm) <= end_min, (
                f"{leg.name} runs to {leg.departure_hhmm}, past the 18:10 window")


def test_a_meal_with_no_room_left_is_skipped_and_said_so():
    # A window closing at 18:05 leaves five minutes — not a dinner. Dropping
    # it silently would leave the traveller wondering where their meal went.
    day = build_day(
        date="2026-07-01", weekday=2, window=("17:50", "18:05"),
        start_loc={"name": "Base", "lat": 0.0, "lon": 0.0},
        end_loc=None, ordered=[], requirements=_requirements(include_meals=True),
        travel_fn=_fake_travel_fn, venue_fn=None,
    )

    meals = [leg for leg in day.legs if leg.kind == "meal"]
    assert meals == []
    assert any("break" in w.lower() for w in day.warnings), day.warnings


# --------------------------------------------------------------------------
# no dead air -- every minute of the day is accounted for
# --------------------------------------------------------------------------

def test_the_day_leaves_no_unexplained_gap_between_legs():
    """A meal has an earliest sensible hour, so a day whose stops finish
    before it used to jump the clock forward and leave a blank stretch: the
    plan simply stopped saying what was happening between 11:12 and lunch.

    The traveller is somewhere during those minutes -- at the stop they just
    visited -- and the plan should say so rather than going quiet.
    """
    ordered = [
        _candidate(place_id=1, lat=0.005, lon=0.0, num_ratings=10, visit_minutes=30),
    ]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "18:00"),
        start_loc=_start_loc(), end_loc=_start_loc(), ordered=ordered,
        requirements=_requirements(include_meals=True),
        travel_fn=_fake_travel_fn, venue_fn=None,
    )

    for earlier, later in zip(day.legs, day.legs[1:]):
        gap = _parse_hhmm(later.arrival_hhmm) - _parse_hhmm(earlier.departure_hhmm)
        # A spot's own buffers -- traffic, parking, the walk in, the queue --
        # are real minutes the plan itemises and the app shows, so they are
        # accounted for rather than dead air.
        explained = sum(later.buffers.values()) if later.kind == "spot" else 0
        assert gap == explained, (
            f"{gap - explained} unexplained minutes between "
            f"'{earlier.name}' ending {earlier.departure_hhmm} and "
            f"'{later.name}' starting {later.arrival_hhmm}")


def test_a_day_with_no_stops_offers_the_time_rather_than_going_silent():
    """The live Glasgow case: an area with no approved spots yet.

    There is no stop to absorb the wait before a meal, so the plan used to
    show the base at 09:00 and then nothing at all until lunch at noon --
    three hours of silence. Unclaimed time is free time, and saying so is
    better than saying nothing.
    """
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "18:00"),
        start_loc=_start_loc(), end_loc=_start_loc(), ordered=[],
        requirements=_requirements(include_meals=True),
        travel_fn=_fake_travel_fn, venue_fn=None,
    )

    for earlier, later in zip(day.legs, day.legs[1:]):
        gap = _parse_hhmm(later.arrival_hhmm) - _parse_hhmm(earlier.departure_hhmm)
        explained = sum(later.buffers.values()) if later.kind == "spot" else 0
        assert gap == explained, (
            f"{gap - explained} silent minutes between '{earlier.name}' "
            f"({earlier.departure_hhmm}) and '{later.name}' "
            f"({later.arrival_hhmm})")

    assert any(leg.kind == "free" for leg in day.legs), \
        "the empty morning should be offered as free time"


# --------------------------------------------------------------------------
# a day's notes are for the traveller, not for the engine
# --------------------------------------------------------------------------

def test_a_days_notes_never_leak_internal_ids():
    """Seen on a real device: "No time left ... for 'Craigmillar Castle'
    (place_id=6); moved out of this day's plan." A place_id is a database
    key. It means nothing to a traveller and should never reach a screen.
    """
    ordered = [
        _candidate(place_id=i, lat=0.02 * i, lon=0.0, num_ratings=10,
                   visit_minutes=180)
        for i in range(1, 6)
    ]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "13:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=_requirements(), travel_fn=_fake_travel_fn, venue_fn=None,
    )

    joined = " ".join(day.warnings)
    assert "place_id" in joined.lower() is False or "place_id" not in joined, joined


def test_a_day_that_could_not_fit_several_spots_says_so_once():
    """One line, not one per place. The places are already recorded in the
    plan's `unscheduled` list with their own reasons -- that is the audit
    trail. Repeating them here, one warning each, filled a card on the trip
    screen with three near-identical sentences the traveller cannot act on.
    """
    ordered = [
        _candidate(place_id=i, lat=0.02 * i, lon=0.0, num_ratings=10,
                   visit_minutes=180)
        for i in range(1, 6)
    ]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "13:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=_requirements(), travel_fn=_fake_travel_fn, venue_fn=None,
    )

    fit = len([leg for leg in day.legs if leg.kind == "spot"])
    assert fit < len(ordered), "fixture must actually overflow the window"

    about_time = [w for w in day.warnings if "fit" in w.lower() or "time" in w.lower()]
    assert len(about_time) == 1, about_time


# --------------------------------------------------------------------------
# travel needs -- a stated need changes the day wherever there is data for
# it, and is flagged as unconfirmed wherever there is not
# --------------------------------------------------------------------------

def _lunch_day(requirements, venues):
    ordered = [_candidate(place_id=1, lat=0.02, lon=0.0, visit_minutes=180)]
    return build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "15:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=requirements, travel_fn=_fake_travel_fn,
        venue_fn=lambda lat, lon: list(venues),
    )


def _osm_venue(name, lat, wheelchair=None, cuisine=None, **diet):
    return {"name": name, "lat": lat, "lon": 0.0, "kind": "restaurant",
            "cuisine": cuisine, "wheelchair": wheelchair, "diet": dict(diet)}


_NEAR_UNTAGGED = _osm_venue("Burger Shack", 0.0201)
_FURTHER_VEGAN = _osm_venue("Green Bowl", 0.0205, vegan="yes")
_FURTHER_HALAL = _osm_venue("Saffron House", 0.0205, halal="yes")
_FURTHER_STEP_FREE = _osm_venue("Level Cafe", 0.0205, wheelchair="yes")


def _meal_leg(day):
    return next(leg for leg in day.legs if leg.kind == "meal")


def test_with_no_needs_the_nearest_venue_is_still_chosen():
    day = _lunch_day(_requirements(include_meals=True), [_FURTHER_VEGAN, _NEAR_UNTAGGED])
    assert _meal_leg(day).name == "Burger Shack"
    assert _meal_leg(day).unverified_needs == []


def test_a_vegan_traveller_gets_the_venue_osm_lists_as_vegan():
    without = _lunch_day(_requirements(include_meals=True), [_NEAR_UNTAGGED, _FURTHER_VEGAN])
    vegan = _lunch_day(_requirements(include_meals=True, dietary_needs=["vegan"]),
                       [_NEAR_UNTAGGED, _FURTHER_VEGAN])
    assert _meal_leg(without).name != _meal_leg(vegan).name
    assert _meal_leg(vegan).name == "Green Bowl"
    assert _meal_leg(vegan).verified_needs == ["vegan"]
    assert _meal_leg(vegan).unverified_needs == []


def test_a_halal_traveller_gets_the_venue_osm_lists_as_halal():
    halal = _lunch_day(_requirements(include_meals=True, dietary_needs=["halal"]),
                       [_NEAR_UNTAGGED, _FURTHER_HALAL])
    assert _meal_leg(halal).name == "Saffron House"


def test_a_wheelchair_user_gets_the_venue_osm_lists_as_wheelchair_accessible():
    step_free = _lunch_day(
        _requirements(include_meals=True, mobility_needs=["wheelchair accessible"]),
        [_NEAR_UNTAGGED, _FURTHER_STEP_FREE])
    assert _meal_leg(step_free).name == "Level Cafe"


def test_a_venue_tagged_no_is_never_chosen_even_when_nearest():
    refuses = _osm_venue("Steakhouse", 0.0201, vegan="no")
    day = _lunch_day(_requirements(include_meals=True, dietary_needs=["vegan"]),
                     [refuses, _osm_venue("Plain Cafe", 0.0205)])
    assert _meal_leg(day).name == "Plain Cafe"


def test_when_nothing_confirms_the_need_the_meal_says_so_instead_of_claiming_it():
    day = _lunch_day(_requirements(include_meals=True, dietary_needs=["vegan"]), [_NEAR_UNTAGGED])
    meal = _meal_leg(day)
    assert meal.name == "Burger Shack"
    assert meal.unverified_needs == ["vegan"]
    assert meal.verified_needs == []
    assert "not confirmed" in meal.note.lower()
    assert any("vegan" in w.lower() and "burger shack" in w.lower() for w in day.warnings)


def test_when_every_venue_refuses_the_need_the_meal_is_a_plain_break():
    day = _lunch_day(_requirements(include_meals=True, dietary_needs=["halal"]),
                     [_osm_venue("Pork Pit", 0.0201, halal="no")])
    meal = _meal_leg(day)
    assert meal.name == "Lunch break"
    assert meal.verified_needs == []
    assert "suitable for your needs" in meal.note


def test_a_diet_need_osm_cannot_tag_is_not_repeated_on_every_meal():
    day = _lunch_day(_requirements(include_meals=True, dietary_needs=["no seafood"]),
                     [_NEAR_UNTAGGED])
    assert _meal_leg(day).unverified_needs == []
    assert not any("no seafood" in w for w in day.warnings)


def test_no_long_walks_keeps_the_walk_to_a_meal_inside_the_days_limit():
    # Lunch falls after the fourth stop (2 km walked), and the only venue is
    # about 1.7 km from there in a straight line -- past the per-walk limit,
    # and past what is left of the day's 3 km.
    ordered = [_candidate(place_id=1, lat=0.005, lon=0.0, visit_minutes=60),
               _candidate(place_id=2, lat=0.010, lon=0.0, visit_minutes=60),
               _candidate(place_id=3, lat=0.015, lon=0.0, visit_minutes=60),
               _candidate(place_id=4, lat=0.020, lon=0.0, visit_minutes=60),
               _candidate(place_id=5, lat=0.025, lon=0.0, visit_minutes=60)]
    far_venue = _osm_venue("Hilltop Cafe", 0.035)
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "18:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=_requirements(travel_mode="walking", include_meals=True,
                                   mobility_needs=["no long walks"]),
        travel_fn=_walk_travel_fn(), venue_fn=lambda lat, lon: [far_venue],
    )
    meal = _meal_leg(day)
    assert meal.name == "Lunch break"
    assert "walking limit" in meal.note


def test_every_spot_is_flagged_unverified_for_wheelchair_access():
    day = _lunch_day(_requirements(mobility_needs=["wheelchair accessible"]), [])
    spot = next(leg for leg in day.legs if leg.kind == "spot")
    assert spot.unverified_needs == ["wheelchair accessible"]


def test_no_needs_leaves_spot_legs_unflagged():
    day = _lunch_day(_requirements(), [])
    spot = next(leg for leg in day.legs if leg.kind == "spot")
    assert spot.unverified_needs == []


def _walk_travel_fn(modes_asked=None):
    """Mode-aware fake: walking is 12 min/km, anything else 3 min/km."""
    def travel_fn(from_lat, from_lon, to_lat, to_lon, mode):
        if modes_asked is not None:
            modes_asked.append(mode)
        dist_km = (abs(to_lat - from_lat) + abs(to_lon - from_lon)) * 100.0
        return dist_km, dist_km * (12.0 if mode == "walking" else 3.0)
    return travel_fn


def _walking_day(requirements, modes_asked=None):
    # Two stops 2 km and then 0.5 km apart: the first hop is a long walk.
    ordered = [_candidate(place_id=1, lat=0.02, lon=0.0, visit_minutes=30),
               _candidate(place_id=2, lat=0.025, lon=0.0, visit_minutes=30)]
    return build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "18:00"),
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=requirements, travel_fn=_walk_travel_fn(modes_asked),
    )


def _travel_legs(day):
    return [leg for leg in day.legs if leg.kind == "travel"]


def test_travel_legs_say_which_mode_they_were_timed_by():
    day = _walking_day(_requirements(travel_mode="walking"))
    assert [leg.mode for leg in _travel_legs(day)] == ["walking", "walking"]


def test_no_long_walks_switches_a_long_hop_to_public_transport():
    without = _walking_day(_requirements(travel_mode="walking"))
    capped = _walking_day(_requirements(travel_mode="walking", mobility_needs=["no long walks"]))
    assert [leg.mode for leg in _travel_legs(capped)] == ["transit", "walking"]
    # The plan is genuinely different: the long hop no longer takes a walk's time.
    assert _travel_legs(capped)[0].duration_minutes < _travel_legs(without)[0].duration_minutes
    assert any("public transport" in w for w in capped.warnings)


def test_no_long_walks_keeps_every_walked_hop_under_the_caps():
    day = _walking_day(_requirements(travel_mode="walking", mobility_needs=["no long walks"]))
    walked = [leg.distance_km for leg in _travel_legs(day) if leg.mode == "walking"]
    assert all(km <= needs.MAX_WALK_LEG_KM for km in walked)
    assert sum(walked) <= needs.MAX_WALK_DAY_KM


def test_no_long_walks_never_changes_a_driving_trip():
    asked = []
    _walking_day(_requirements(travel_mode="driving", mobility_needs=["no long walks"]), asked)
    assert set(asked) == {"driving"}


def test_the_day_total_cap_switches_hops_once_the_day_has_walked_enough():
    # Six 0.8 km hops and a 0.8 km walk home: each one short, 5.6 km together.
    ordered = [_candidate(place_id=i, lat=0.008 * i, lon=0.0, visit_minutes=10)
               for i in range(1, 7)]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "18:00"),
        start_loc=_start_loc(), end_loc=_start_loc(lat=0.056), ordered=ordered,
        requirements=_requirements(travel_mode="walking", mobility_needs=["no long walks"]),
        travel_fn=_walk_travel_fn(),
    )
    walked = [leg.distance_km for leg in _travel_legs(day) if leg.mode == "walking"]
    assert sum(walked) <= needs.MAX_WALK_DAY_KM
    assert any(leg.mode == "transit" for leg in _travel_legs(day))
    # The walk home is held to the same total.
    assert _travel_legs(day)[-1].mode == "transit"
