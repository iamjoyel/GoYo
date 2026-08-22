"""Spec for itinerary/validation.py -- check a built day against the real
world (Task C8, RED).

This module does not implement anything; it is the executable spec that
itinerary/validation.py must satisfy. It is written and run BEFORE
validation.py exists, so collecting it currently fails on import -- that
failure is the expected "RED" state of this task.

--------------------------------------------------------------------------
Spec: itinerary/validation.py must expose

    validate_day(day, weekday, window, requirements, hours_by_place_id,
                 pace_limit=None) -> list[dict]

    day: a scheduling.py-shaped Day (itinerary/types.py) -- read, never
        mutated, never raised out of.
    weekday: 0=Monday..6=Sunday (same convention as hours.py/scheduling.py).
    window: (start_hhmm, end_hhmm) -- the day's touring window.
    requirements: TripRequirements -- only pace_limit's caller-supplied
        value matters here directly; must_see_ids is deliberately NOT
        consulted (see the dedicated test below for why).
    hours_by_place_id: dict[int, WeeklyHours-shaped object], duck-typed
        (is_open_at / open_minutes_in_window / hours_known), matching
        filtering.py's own approach -- no import of hours.py needed.
    pace_limit: int | None -- max 'spot' legs allowed on the day; None
        skips the check entirely.

Returns a list of {"kind": str, "place_id": int|None, "detail": str,
"severity": "hard"|"soft"} violations. NEVER raises, NEVER mutates `day` --
the repair stage (a later task) decides what to do with each violation;
a validator that throws leaves the caller with no plan at all.

Checks under test:
  1. closed_on_arrival (hard) -- a 'spot' leg arrives while the place is
     shut, per hours_by_place_id[place_id].is_open_at(weekday, minute).
  2. hours_unverified (soft) -- hours_known is False (or no entry at all
     for that place_id): unknown must never be reported as "closed",
     since most GoYo places have no hours on record.
  3. closes_before_departure (hard) -- arrival was fine but the place
     shuts before the visit's scheduled departure.
  4. outside_window (hard) -- any leg starting before the window opens or
     ending after it closes.
  5. time_reversal (hard) -- a leg arrives before the previous leg
     departed. Scheduling should never produce this; asserting it here
     catches a scheduling regression rather than trusting one blindly.
  6. pace_exceeded (soft) -- more 'spot' legs than pace_limit, only when
     pace_limit is given.
  7. malformed_leg_time / malformed_window (soft) -- garbage or missing
     "HH:MM" strings degrade to a violation, never an exception.
  8. Missing must-sees are deliberately NOT checked here -- a must-see
     absent from THIS day may be scheduled on another; only something
     that sees the whole Plan could tell the difference.

No test in this file touches the network, main.py, or any third-party
package -- see itinerary/types.py's module docstring for why the whole
package holds to that rule.
--------------------------------------------------------------------------
"""

from __future__ import annotations

import copy

import pytest

# This import is the RED failure: itinerary/validation.py does not exist yet.
from itinerary.validation import validate_day
from itinerary.hours import build_weekly_hours
from itinerary.scheduling import build_day
from itinerary.types import Area, Candidate, Day, Leg, TripRequirements

MONDAY, TUESDAY, WEDNESDAY, THURSDAY, FRIDAY, SATURDAY, SUNDAY = range(7)


# --------------------------------------------------------------------------
# local, test-only helpers -- independent of validation.py's internals, so
# these tests exercise the public contract, not the implementation.
# --------------------------------------------------------------------------

def _area():
    return Area(name="Testland", osm_type="relation", osm_id=1, bbox=(0.0, 1.0, 0.0, 1.0))


def _requirements(**overrides):
    defaults = dict(
        area=_area(),
        start_date="2026-07-01",
        end_date="2026-07-01",
    )
    defaults.update(overrides)
    return TripRequirements(**defaults)


def _leg(kind="spot", name="Place", lat=0.0, lon=0.0, arrival="10:00", departure="11:00",
         duration=60, place_id=1, buffers=None, note=None):
    return Leg(
        kind=kind, name=name, lat=lat, lon=lon,
        arrival_hhmm=arrival, departure_hhmm=departure,
        duration_minutes=duration, place_id=place_id,
        buffers=buffers or {}, note=note,
    )


def _day(legs, day_index=0, date="2026-07-01"):
    return Day(day_index=day_index, date=date, legs=list(legs))


def _hours(weekday_rows=None, opening_time=None, closing_time=None,
           is_24_hours=False, last_admission_minutes=None):
    return build_weekly_hours(
        weekday_rows=weekday_rows or [],
        opening_time=opening_time,
        closing_time=closing_time,
        is_24_hours=is_24_hours,
        last_admission_minutes=last_admission_minutes,
    )


def _fake_travel_fn(from_lat, from_lon, to_lat, to_lon, mode):
    """Deterministic, synthetic travel model -- no network, no OSRM, no
    real geography. Matches test_scheduling.py's own fake."""
    dist_km = (abs(to_lat - from_lat) + abs(to_lon - from_lon)) * 100.0
    minutes = dist_km * 2.0
    return dist_km, minutes


# --------------------------------------------------------------------------
# clean day
# --------------------------------------------------------------------------

def test_clean_day_returns_no_violations():
    hours = _hours(opening_time="09:00", closing_time="18:00")
    legs = [
        _leg(kind="stay", name="Hotel", arrival="09:00", departure="09:00", duration=0, place_id=None),
        _leg(kind="travel", name="Travel to Place", arrival="09:00", departure="09:15", duration=15, place_id=None),
        _leg(kind="spot", name="Place", arrival="09:15", departure="10:15", duration=60, place_id=1),
    ]
    day = _day(legs)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "18:00"),
        requirements=_requirements(), hours_by_place_id={1: hours},
    )

    assert violations == []


# --------------------------------------------------------------------------
# check 1: closed on arrival
# --------------------------------------------------------------------------

def test_closed_on_arrival_is_hard_violation():
    hours = _hours(opening_time="09:00", closing_time="12:00")
    legs = [_leg(kind="spot", name="Museum", arrival="13:00", departure="14:00", place_id=1)]
    day = _day(legs)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "18:00"),
        requirements=_requirements(), hours_by_place_id={1: hours},
    )

    assert len(violations) == 1
    v = violations[0]
    assert v["kind"] == "closed_on_arrival"
    assert v["place_id"] == 1
    assert v["severity"] == "hard"


# --------------------------------------------------------------------------
# check 2: hours unverified (unknown hours, not "closed")
# --------------------------------------------------------------------------

def test_unknown_hours_gives_soft_unverified_not_hard_closed():
    hours = _hours()  # nothing on record at all -- hours_known is False
    legs = [_leg(kind="spot", name="Mystery Place", arrival="03:00", departure="04:00", place_id=1)]
    day = _day(legs)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("00:00", "23:59"),
        requirements=_requirements(), hours_by_place_id={1: hours},
    )

    assert len(violations) == 1
    assert violations[0]["kind"] == "hours_unverified"
    assert violations[0]["severity"] == "soft"
    assert violations[0]["place_id"] == 1


def test_missing_hours_entry_handled_gracefully():
    legs = [_leg(kind="spot", name="No Data On Record", arrival="10:00", departure="11:00", place_id=99)]
    day = _day(legs)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "18:00"),
        requirements=_requirements(), hours_by_place_id={},
    )

    assert len(violations) == 1
    assert violations[0]["kind"] == "hours_unverified"
    assert violations[0]["severity"] == "soft"
    assert violations[0]["place_id"] == 99


# --------------------------------------------------------------------------
# check 3: still there after closing
# --------------------------------------------------------------------------

def test_departs_after_closing_even_though_arrival_was_fine():
    hours = _hours(opening_time="09:00", closing_time="12:00")
    legs = [_leg(kind="spot", name="Museum", arrival="11:30", departure="12:30", place_id=1)]
    day = _day(legs)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "18:00"),
        requirements=_requirements(), hours_by_place_id={1: hours},
    )

    assert len(violations) == 1
    assert violations[0]["kind"] == "closes_before_departure"
    assert violations[0]["place_id"] == 1
    assert violations[0]["severity"] == "hard"


# --------------------------------------------------------------------------
# check 4: outside the day window
# --------------------------------------------------------------------------

def test_leg_before_window_open_is_violation():
    hours = _hours(is_24_hours=True)
    legs = [_leg(kind="spot", name="Early Bird", arrival="07:00", departure="08:00", place_id=1)]
    day = _day(legs)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "18:00"),
        requirements=_requirements(), hours_by_place_id={1: hours},
    )

    kinds = [v["kind"] for v in violations]
    assert "outside_window" in kinds
    outside = next(v for v in violations if v["kind"] == "outside_window")
    assert outside["severity"] == "hard"


def test_leg_ending_after_window_close_is_violation():
    hours = _hours(is_24_hours=True)
    legs = [_leg(kind="spot", name="Late Stop", arrival="17:00", departure="19:00", place_id=1)]
    day = _day(legs)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "18:00"),
        requirements=_requirements(), hours_by_place_id={1: hours},
    )

    kinds = [v["kind"] for v in violations]
    assert "outside_window" in kinds


# --------------------------------------------------------------------------
# check 5: time runs backwards
# --------------------------------------------------------------------------

def test_time_reversal_hard_violation_on_deliberately_broken_day():
    # scheduling.py should never produce this -- hand-build a broken day
    # (per the task's instructions) to prove the check actually fires.
    hours = _hours(is_24_hours=True)
    legs = [
        _leg(kind="spot", name="First", arrival="10:00", departure="11:00", place_id=1),
        _leg(kind="spot", name="Second", arrival="10:30", departure="11:30", place_id=2),
    ]
    day = _day(legs)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "20:00"),
        requirements=_requirements(), hours_by_place_id={1: hours, 2: hours},
    )

    kinds = [v["kind"] for v in violations]
    assert "time_reversal" in kinds
    reversal = next(v for v in violations if v["kind"] == "time_reversal")
    assert reversal["severity"] == "hard"


# --------------------------------------------------------------------------
# check 6: pace exceeded
# --------------------------------------------------------------------------

def test_pace_exceeded_is_soft_violation():
    hours = _hours(is_24_hours=True)
    legs = [
        _leg(kind="spot", name=f"Spot {i}", arrival=f"{9 + i:02d}:00", departure=f"{9 + i:02d}:30", place_id=i)
        for i in range(4)
    ]
    day = _day(legs)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "20:00"),
        requirements=_requirements(), hours_by_place_id={i: hours for i in range(4)},
        pace_limit=2,
    )

    pace_violations = [v for v in violations if v["kind"] == "pace_exceeded"]
    assert len(pace_violations) == 1
    assert pace_violations[0]["severity"] == "soft"


def test_pace_limit_none_skips_the_check():
    hours = _hours(is_24_hours=True)
    legs = [
        _leg(kind="spot", name=f"Spot {i}", arrival=f"{9 + i:02d}:00", departure=f"{9 + i:02d}:30", place_id=i)
        for i in range(10)
    ]
    day = _day(legs)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "20:00"),
        requirements=_requirements(), hours_by_place_id={i: hours for i in range(10)},
        pace_limit=None,
    )

    assert not any(v["kind"] == "pace_exceeded" for v in violations)


# --------------------------------------------------------------------------
# malformed input never raises
# --------------------------------------------------------------------------

def test_malformed_leg_times_do_not_raise():
    hours = _hours(is_24_hours=True)
    legs = [
        _leg(kind="spot", name="Garbled", arrival="not-a-time", departure="11:00", place_id=1),
        _leg(kind="spot", name="Missing", arrival="10:00", departure="", place_id=2),
        _leg(kind="spot", name="Fine", arrival="12:00", departure="13:00", place_id=3),
    ]
    day = _day(legs)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "18:00"),
        requirements=_requirements(), hours_by_place_id={1: hours, 2: hours, 3: hours},
    )

    kinds = [v["kind"] for v in violations]
    assert kinds.count("malformed_leg_time") == 2
    # the well-formed third leg is still checked normally, and is clean.
    assert "closed_on_arrival" not in kinds
    assert "time_reversal" not in kinds


def test_malformed_window_does_not_raise_and_skips_window_check():
    hours = _hours(is_24_hours=True)
    legs = [_leg(kind="spot", name="Place", arrival="10:00", departure="11:00", place_id=1)]
    day = _day(legs)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("not-a-time", "18:00"),
        requirements=_requirements(), hours_by_place_id={1: hours},
    )

    kinds = [v["kind"] for v in violations]
    assert "malformed_window" in kinds
    assert "outside_window" not in kinds


# --------------------------------------------------------------------------
# does not mutate the Day
# --------------------------------------------------------------------------

def test_validate_day_does_not_mutate_the_day():
    hours = _hours(opening_time="09:00", closing_time="10:00")
    legs = [_leg(kind="spot", name="Museum", arrival="13:00", departure="14:00", place_id=1)]
    day = _day(legs)
    before = copy.deepcopy(day)

    validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "18:00"),
        requirements=_requirements(), hours_by_place_id={1: hours},
    )

    assert day == before


# --------------------------------------------------------------------------
# missing must-sees are deliberately out of scope
# --------------------------------------------------------------------------

def test_missing_must_see_on_this_day_is_not_flagged():
    # validate_day intentionally does NOT check must-see completeness -- a
    # must-see absent from THIS day may well be scheduled on another day of
    # the trip. Only something with visibility into the whole Plan (not
    # this function, which only ever sees one Day) could tell "missing
    # entirely" apart from "scheduled elsewhere", so that check belongs at
    # the Plan level, not here.
    requirements = _requirements(must_see_ids=[999])
    hours = _hours(is_24_hours=True)
    legs = [_leg(kind="spot", name="Place", arrival="10:00", departure="11:00", place_id=1)]
    day = _day(legs)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "18:00"),
        requirements=requirements, hours_by_place_id={1: hours},
    )

    assert violations == []


# --------------------------------------------------------------------------
# realistic day built via scheduling.build_day
# --------------------------------------------------------------------------

def test_realistic_scheduled_day_with_generous_hours_validates_clean():
    candidates = [
        Candidate(place_id=1, name="A", lat=0.05, lon=0.0, visit_minutes=60),
        Candidate(place_id=2, name="B", lat=0.10, lon=0.0, visit_minutes=45),
    ]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "20:00"),
        start_loc={"name": "Hotel", "lat": 0.0, "lon": 0.0}, end_loc=None,
        ordered=candidates, requirements=_requirements(include_meals=False),
        travel_fn=_fake_travel_fn,
    )
    hours = _hours(is_24_hours=True)

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "20:00"),
        requirements=_requirements(), hours_by_place_id={1: hours, 2: hours},
    )

    assert violations == []


def test_realistic_scheduled_day_flags_a_spot_that_is_actually_closed():
    candidates = [
        Candidate(place_id=1, name="A", lat=0.05, lon=0.0, visit_minutes=60),
    ]
    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=("09:00", "20:00"),
        start_loc={"name": "Hotel", "lat": 0.0, "lon": 0.0}, end_loc=None,
        ordered=candidates, requirements=_requirements(include_meals=False),
        travel_fn=_fake_travel_fn,
    )
    # This place is only ever open at midnight -- whatever time build_day
    # scheduled the visit for during the 09:00-20:00 window, it's shut.
    hours = _hours(weekday_rows=[
        {"weekday": WEDNESDAY, "opens": "00:00", "closes": "00:05", "closed": False},
    ])

    violations = validate_day(
        day, weekday=WEDNESDAY, window=("09:00", "20:00"),
        requirements=_requirements(), hours_by_place_id={1: hours},
    )

    assert any(v["kind"] == "closed_on_arrival" and v["place_id"] == 1 for v in violations)


# ── Added after integration (C10) exposed a three-module disagreement ────────

def test_the_journey_home_may_overrun_the_window_without_being_a_hard_defect():
    """scheduling.py guarantees the day always makes it back, explicitly
    allowing the closing leg to run past the window. Reporting that as a HARD
    outside_window violation asked repair.py to fix something it structurally
    cannot: the leg carries no place_id, so there is no stop to move, shorten
    or drop, and the day stayed permanently invalid with an empty repair log.

    It is still worth telling the traveller they get back late, so it is
    reported — softly, as `late_return`.
    """
    legs = [
        _leg(kind="stay", name="Base", arrival="09:00", departure="09:00"),
        _leg(kind="spot", name="Castle", arrival="09:30", departure="11:00"),
        _leg(kind="travel", name="Drive home", arrival="11:00", departure="19:30"),
        _leg(kind="stay", name="Base", arrival="19:30", departure="19:30"),
    ]
    for leg in legs:
        if leg.kind in ("stay", "travel"):
            leg.place_id = None

    violations = validate_day(
        _day(legs), weekday=2, window=("09:00", "18:00"),
        requirements=_requirements(),
        hours_by_place_id={legs[1].place_id: _hours(opening_time="09:00", closing_time="17:00")},
    )

    kinds = {v["kind"] for v in violations}
    assert "late_return" in kinds
    assert "outside_window" not in kinds
    late = [v for v in violations if v["kind"] == "late_return"]
    assert all(v["severity"] == "soft" for v in late)
    # Nothing about getting home late makes the day itself unschedulable.
    assert not [v for v in violations if v["severity"] == "hard"]
