"""Spec for itinerary/repair.py -- fix a day that failed validation (Task
C9, RED).

This module does not implement anything; it is the executable spec that
itinerary/repair.py must satisfy. It is written and run BEFORE repair.py
exists, so collecting it currently fails on import -- that failure is the
expected "RED" state of this task.

--------------------------------------------------------------------------
Spec: itinerary/repair.py must expose

    repair_day(day, weekday, window, start_loc, end_loc, ordered,
               requirements, travel_fn, venue_fn, hours_by_place_id,
               alternatives=None, pace_limit=None) -> (Day, list[str])

Ladder under test, tried in order, first rung that validates clean (or at
least strictly reduces the day's HARD violation count) wins:

  1. reorder    -- move the problem stop to the front of the day.
  2. shorten    -- trim its visit toward a documented floor.
  3. substitute -- swap it for the nearest comparable place in
                   `alternatives`, preferring a shared category.
  4. drop       -- remove it. Last resort, and the only rung allowed to
                   lose a requirements.must_see_ids stop -- and when it
                   does, the log must say so plainly.

hours_unverified is soft, not a defect -- a day with only soft violations
must come back untouched, with an empty log. Every rung must re-validate
via validation.validate_day and only keep a rebuild with strictly fewer
HARD violations than before it. Neither `day` nor `ordered` may be
mutated; a repaired day is always a fresh object.

No test in this file touches the network, main.py, or any third-party
package -- see itinerary/types.py's module docstring for why the whole
package holds to that rule.
--------------------------------------------------------------------------
"""

from __future__ import annotations

import copy

import pytest

# This import is the RED failure: itinerary/repair.py does not exist yet.
from itinerary.repair import repair_day
from itinerary.hours import build_weekly_hours
from itinerary.scheduling import build_day
from itinerary.validation import validate_day
from itinerary.types import Area, Candidate, Day, Leg, TripRequirements

MONDAY, TUESDAY, WEDNESDAY, THURSDAY, FRIDAY, SATURDAY, SUNDAY = range(7)


# --------------------------------------------------------------------------
# local, test-only helpers -- independent of repair.py's internals, so
# these tests exercise the public contract, not the implementation.
# Mirrors test_scheduling.py / test_validation.py's own helpers.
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


def _candidate(place_id, name, lat=0.01, lon=0.0, visit_minutes=45,
                category_names=None, num_ratings=0):
    return Candidate(
        place_id=place_id, name=name, lat=lat, lon=lon,
        visit_minutes=visit_minutes, num_ratings=num_ratings,
        category_names=category_names or [],
    )


def _start_loc(lat=0.0, lon=0.0, name="Hotel GoYo"):
    return {"name": name, "lat": lat, "lon": lon}


def _fake_travel_fn(from_lat, from_lon, to_lat, to_lon, mode):
    """Deterministic, synthetic travel model -- no network, no OSRM, no
    real geography. Matches test_scheduling.py's and test_validation.py's
    own fake: 1 degree of lat/lon is 100 km, and the trip is a flat
    30 km/h (minutes = distance_km * 2)."""
    dist_km = (abs(to_lat - from_lat) + abs(to_lon - from_lon)) * 100.0
    minutes = dist_km * 2.0
    return dist_km, minutes


def _hours(weekday_rows=None, opening_time=None, closing_time=None,
            is_24_hours=False, last_admission_minutes=None):
    return build_weekly_hours(
        weekday_rows=weekday_rows or [],
        opening_time=opening_time,
        closing_time=closing_time,
        is_24_hours=is_24_hours,
        last_admission_minutes=last_admission_minutes,
    )


def _leg(kind="spot", name="Place", lat=0.0, lon=0.0, arrival="10:00", departure="11:00",
         duration=60, place_id=1):
    return Leg(
        kind=kind, name=name, lat=lat, lon=lon,
        arrival_hhmm=arrival, departure_hhmm=departure,
        duration_minutes=duration, place_id=place_id,
    )


def _day(legs, day_index=0, date="2026-07-01"):
    return Day(day_index=day_index, date=date, legs=list(legs))


def _hard_kinds(violations):
    return [v["kind"] for v in violations if v["severity"] == "hard"]


# A window clear of both rush-hour bands (07:30-09:30, 16:30-19:00), so the
# fake travel_fn's buffers stay simple and predictable across every test.
_WINDOW = ("11:00", "20:00")


# --------------------------------------------------------------------------
# rung 1: reorder -- a stop that closes early is moved to the front
# --------------------------------------------------------------------------

def test_closed_on_arrival_is_repaired_by_reordering_to_the_front():
    # "Early Castle" only stays open until noon. Visited SECOND (after the
    # all-day museum), the day's clock has drifted well past that by the
    # time it's reached -- closed_on_arrival. Visited FIRST, at the top of
    # the window, it's easily still open.
    early_castle = _candidate(1, "Early Castle", lat=0.01, lon=0.0, visit_minutes=20)
    late_museum = _candidate(2, "Late Museum", lat=0.02, lon=0.0, visit_minutes=60)
    ordered = [late_museum, early_castle]
    requirements = _requirements()

    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=_WINDOW,
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=requirements, travel_fn=_fake_travel_fn,
    )
    hours_by_place_id = {
        1: _hours(weekday_rows=[{"weekday": WEDNESDAY, "opens": "09:00", "closes": "12:00", "closed": False}]),
        2: _hours(is_24_hours=True),
    }

    baseline = validate_day(day, WEDNESDAY, _WINDOW, requirements, hours_by_place_id)
    assert "closed_on_arrival" in _hard_kinds(baseline)

    repaired, log = repair_day(
        day, WEDNESDAY, _WINDOW, _start_loc(), None, ordered, requirements,
        _fake_travel_fn, None, hours_by_place_id,
    )

    after = validate_day(repaired, WEDNESDAY, _WINDOW, requirements, hours_by_place_id)
    assert _hard_kinds(after) == []
    assert len(log) == 1
    assert "Early Castle" in log[0] and "moved" in log[0]
    # The repair actually reordered the stop, not just relabelled the leg.
    spot_names_in_order = [leg.name for leg in repaired.legs if leg.kind == "spot"]
    assert spot_names_in_order == ["Early Castle", "Late Museum"]


# --------------------------------------------------------------------------
# rung 2: shorten -- a visit that overruns closing is trimmed to the floor
# --------------------------------------------------------------------------

def test_visit_that_overruns_closing_is_repaired_by_shortening():
    # A single stop, already first (so rung 1 -- reorder -- is a structural
    # no-op: there's nowhere earlier to move it). Its 90-minute visit runs
    # well past the 12:00 close; trimmed to the floor it comfortably fits.
    cathedral = _candidate(1, "Old Cathedral", lat=0.01, lon=0.0, visit_minutes=90)
    ordered = [cathedral]
    requirements = _requirements()

    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=_WINDOW,
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=requirements, travel_fn=_fake_travel_fn,
    )
    hours_by_place_id = {
        1: _hours(weekday_rows=[{"weekday": WEDNESDAY, "opens": "09:00", "closes": "12:00", "closed": False}]),
    }

    baseline = validate_day(day, WEDNESDAY, _WINDOW, requirements, hours_by_place_id)
    assert "closes_before_departure" in _hard_kinds(baseline)

    repaired, log = repair_day(
        day, WEDNESDAY, _WINDOW, _start_loc(), None, ordered, requirements,
        _fake_travel_fn, None, hours_by_place_id,
    )

    after = validate_day(repaired, WEDNESDAY, _WINDOW, requirements, hours_by_place_id)
    assert _hard_kinds(after) == []
    assert len(log) == 1
    assert "shortened" in log[0] and "Old Cathedral" in log[0]
    spot_leg = next(leg for leg in repaired.legs if leg.kind == "spot")
    assert spot_leg.duration_minutes == 20  # trimmed straight to the documented floor
    assert spot_leg.duration_minutes < cathedral.visit_minutes


# --------------------------------------------------------------------------
# rung 3: substitute -- a place closed all day is swapped for a comparable
# open one, preferring a shared category over raw distance
# --------------------------------------------------------------------------

def test_closed_all_day_stop_is_substituted_for_nearest_same_category_alternative():
    # Closed every minute of Wednesday -- neither reordering (arrival time
    # changes, but it's shut regardless of when) nor shortening (duration
    # doesn't touch arrival at all) can fix this; only a different place
    # can. Two alternatives are offered: a same-category place that is
    # FARTHER away, and a different-category place that is much CLOSER --
    # proving category match outranks raw distance.
    locked_museum = _candidate(3, "Locked Museum", lat=0.01, lon=0.0, visit_minutes=45,
                                category_names=["museum"])
    ordered = [locked_museum]
    requirements = _requirements()

    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=_WINDOW,
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=requirements, travel_fn=_fake_travel_fn,
    )

    far_but_same_category = _candidate(4, "Open Gallery", lat=0.05, lon=0.0,
                                        visit_minutes=45, category_names=["museum"])
    near_but_other_category = _candidate(5, "Nearby Cafe", lat=0.011, lon=0.0,
                                          visit_minutes=45, category_names=["cafe"])
    alternatives = [far_but_same_category, near_but_other_category]

    hours_by_place_id = {
        3: _hours(weekday_rows=[{"weekday": WEDNESDAY, "opens": "09:00", "closes": "18:00", "closed": True}]),
        4: _hours(is_24_hours=True),
        5: _hours(is_24_hours=True),
    }

    baseline = validate_day(day, WEDNESDAY, _WINDOW, requirements, hours_by_place_id)
    assert _hard_kinds(baseline) == ["closed_on_arrival"]

    repaired, log = repair_day(
        day, WEDNESDAY, _WINDOW, _start_loc(), None, ordered, requirements,
        _fake_travel_fn, None, hours_by_place_id, alternatives=alternatives,
    )

    after = validate_day(repaired, WEDNESDAY, _WINDOW, requirements, hours_by_place_id)
    assert _hard_kinds(after) == []
    assert len(log) == 1
    assert "substituted" in log[0] and "Open Gallery" in log[0] and "Locked Museum" in log[0]
    spot_names = [leg.name for leg in repaired.legs if leg.kind == "spot"]
    assert spot_names == ["Open Gallery"]
    assert "Nearby Cafe" not in spot_names  # closer, but the wrong category


# --------------------------------------------------------------------------
# rung 4: drop -- nothing else works, and the reason is logged
# --------------------------------------------------------------------------

def test_closed_all_day_stop_with_no_alternatives_is_dropped_with_reason_logged():
    locked_museum = _candidate(3, "Locked Museum", lat=0.01, lon=0.0, visit_minutes=45,
                                category_names=["museum"])
    ordered = [locked_museum]
    requirements = _requirements()  # no must_see_ids -- an ordinary stop

    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=_WINDOW,
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=requirements, travel_fn=_fake_travel_fn,
    )
    hours_by_place_id = {
        3: _hours(weekday_rows=[{"weekday": WEDNESDAY, "opens": "09:00", "closes": "18:00", "closed": True}]),
    }

    repaired, log = repair_day(
        day, WEDNESDAY, _WINDOW, _start_loc(), None, ordered, requirements,
        _fake_travel_fn, None, hours_by_place_id, alternatives=None,
    )

    after = validate_day(repaired, WEDNESDAY, _WINDOW, requirements, hours_by_place_id)
    assert _hard_kinds(after) == []
    assert not any(leg.kind == "spot" for leg in repaired.legs)
    assert len(log) == 1
    assert "dropped" in log[0] and "Locked Museum" in log[0]
    assert "explicitly" not in log[0]  # this is the plain drop, not the must-see one


# --------------------------------------------------------------------------
# must-see rule: preserved through rungs 1-3, dropped only as a last
# resort, with an explicit log line
# --------------------------------------------------------------------------

def test_must_see_survives_earlier_rungs_and_is_only_dropped_last_with_explicit_log():
    locked_museum = _candidate(3, "Locked Museum", lat=0.01, lon=0.0, visit_minutes=45,
                                category_names=["museum"])
    ordered = [locked_museum]
    # Same unfixable-by-1/2/3 stop as the plain-drop test above, but this
    # time it's something the traveller explicitly asked for.
    requirements = _requirements(must_see_ids=[3])

    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=_WINDOW,
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=requirements, travel_fn=_fake_travel_fn,
    )
    hours_by_place_id = {
        3: _hours(weekday_rows=[{"weekday": WEDNESDAY, "opens": "09:00", "closes": "18:00", "closed": True}]),
    }

    repaired, log = repair_day(
        day, WEDNESDAY, _WINDOW, _start_loc(), None, ordered, requirements,
        _fake_travel_fn, None, hours_by_place_id, alternatives=None,
    )

    assert not any(leg.kind == "spot" for leg in repaired.legs)  # it still had to go
    assert len(log) == 1
    # The log must say PLAINLY that an explicitly requested place could not
    # be fitted -- this is the one outcome the task treats as worse than an
    # imperfect day, so it may never be silent about it.
    assert "Locked Museum" in log[0]
    assert "explicitly" in log[0]
    assert "could not fit" in log[0] or "last resort" in log[0]


# --------------------------------------------------------------------------
# hours_unverified is not a defect -- never triggers a repair
# --------------------------------------------------------------------------

def test_hours_unverified_alone_triggers_no_repair():
    # No hours on record at all for this place -- validate_day reports
    # this as a SOFT hours_unverified, never as a hard "closed". Rebuilding
    # around it would invent a defect that was never actually there.
    legs = [_leg(kind="spot", name="Mystery Place", arrival="12:00", departure="13:00", place_id=1)]
    day = _day(legs)
    requirements = _requirements()

    baseline = validate_day(day, WEDNESDAY, _WINDOW, requirements, hours_by_place_id={})
    assert baseline != []
    assert _hard_kinds(baseline) == []
    assert [v["kind"] for v in baseline] == ["hours_unverified"]

    repaired, log = repair_day(
        day, WEDNESDAY, _WINDOW, _start_loc(), None, ordered=[], requirements=requirements,
        travel_fn=_fake_travel_fn, venue_fn=None, hours_by_place_id={},
    )

    assert repaired == day
    assert repaired is not day
    assert log == []


# --------------------------------------------------------------------------
# an already-clean day is returned unchanged
# --------------------------------------------------------------------------

def test_already_clean_day_is_returned_unchanged_with_empty_log():
    a = _candidate(1, "Place A", lat=0.02, lon=0.0, visit_minutes=45)
    b = _candidate(2, "Place B", lat=0.04, lon=0.0, visit_minutes=30)
    ordered = [a, b]
    requirements = _requirements()

    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=_WINDOW,
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=requirements, travel_fn=_fake_travel_fn,
    )
    hours_by_place_id = {1: _hours(is_24_hours=True), 2: _hours(is_24_hours=True)}

    baseline = validate_day(day, WEDNESDAY, _WINDOW, requirements, hours_by_place_id)
    assert baseline == []

    repaired, log = repair_day(
        day, WEDNESDAY, _WINDOW, _start_loc(), None, ordered, requirements,
        _fake_travel_fn, None, hours_by_place_id,
    )

    assert repaired == day
    assert repaired is not day
    assert log == []


# --------------------------------------------------------------------------
# termination on a pathological, genuinely-unfixable input
# --------------------------------------------------------------------------

def test_terminates_on_pathological_day_it_cannot_fix():
    # A hand-broken day whose only hard violation (time_reversal between
    # two non-spot legs) carries no place_id at all, and `ordered` is
    # empty -- there is no candidate anywhere for any rung to act on. This
    # is repair.py's genuine dead end: it must give up promptly rather
    # than loop, returning the day exactly as given (still carrying the
    # violation) with nothing logged.
    legs = [
        _leg(kind="stay", name="Hotel", arrival="11:00", departure="11:00", duration=0, place_id=None),
        _leg(kind="stay", name="Somewhere", arrival="10:30", departure="10:30", duration=0, place_id=None),
    ]
    day = _day(legs)
    requirements = _requirements()

    baseline = validate_day(day, WEDNESDAY, _WINDOW, requirements, hours_by_place_id={})
    assert "time_reversal" in _hard_kinds(baseline)

    repaired, log = repair_day(
        day, WEDNESDAY, _WINDOW, _start_loc(), None, ordered=[], requirements=requirements,
        travel_fn=_fake_travel_fn, venue_fn=None, hours_by_place_id={},
    )

    after = validate_day(repaired, WEDNESDAY, _WINDOW, requirements, hours_by_place_id={})
    assert "time_reversal" in _hard_kinds(after)  # still broken -- an imperfect day, not a crash
    assert log == []
    assert repaired == day
    assert repaired is not day


# --------------------------------------------------------------------------
# inputs are never mutated
# --------------------------------------------------------------------------

def test_repair_day_does_not_mutate_day_or_ordered():
    early_castle = _candidate(1, "Early Castle", lat=0.01, lon=0.0, visit_minutes=20)
    late_museum = _candidate(2, "Late Museum", lat=0.02, lon=0.0, visit_minutes=60)
    ordered = [late_museum, early_castle]
    requirements = _requirements()

    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=_WINDOW,
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=requirements, travel_fn=_fake_travel_fn,
    )
    hours_by_place_id = {
        1: _hours(weekday_rows=[{"weekday": WEDNESDAY, "opens": "09:00", "closes": "12:00", "closed": False}]),
        2: _hours(is_24_hours=True),
    }

    day_before = copy.deepcopy(day)
    ordered_before = copy.deepcopy(ordered)

    repaired, log = repair_day(
        day, WEDNESDAY, _WINDOW, _start_loc(), None, ordered, requirements,
        _fake_travel_fn, None, hours_by_place_id,
    )

    # A repair genuinely happened (otherwise this test would not be
    # exercising the mutation risk it's meant to catch)...
    assert log != []
    # ...yet the caller's own objects are untouched.
    assert day == day_before
    assert ordered == ordered_before


# --------------------------------------------------------------------------
# pace_limit and hours_by_place_id are threaded through to every rebuild
# --------------------------------------------------------------------------

def test_pace_limit_is_honoured_during_repair_revalidation():
    # pace_exceeded is soft, so it never blocks a repair by itself -- but
    # this proves pace_limit actually reaches validate_day on every
    # rebuild attempt inside repair_day, not just the outer check.
    early_castle = _candidate(1, "Early Castle", lat=0.01, lon=0.0, visit_minutes=20)
    late_museum = _candidate(2, "Late Museum", lat=0.02, lon=0.0, visit_minutes=60)
    ordered = [late_museum, early_castle]
    requirements = _requirements()

    day = build_day(
        date="2026-07-01", weekday=WEDNESDAY, window=_WINDOW,
        start_loc=_start_loc(), end_loc=None, ordered=ordered,
        requirements=requirements, travel_fn=_fake_travel_fn,
    )
    hours_by_place_id = {
        1: _hours(weekday_rows=[{"weekday": WEDNESDAY, "opens": "09:00", "closes": "12:00", "closed": False}]),
        2: _hours(is_24_hours=True),
    }

    repaired, log = repair_day(
        day, WEDNESDAY, _WINDOW, _start_loc(), None, ordered, requirements,
        _fake_travel_fn, None, hours_by_place_id, pace_limit=1,
    )

    after = validate_day(repaired, WEDNESDAY, _WINDOW, requirements, hours_by_place_id, pace_limit=1)
    assert _hard_kinds(after) == []  # the hard conflict is still resolved
    assert any(v["kind"] == "pace_exceeded" for v in after)  # and the soft one still surfaces
