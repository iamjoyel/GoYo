"""Spec for itinerary/filtering.py -- day-independent hard exclusions (Task C4, RED).

This module does not implement anything; it is the executable spec that
itinerary/filtering.py must satisfy. It is written and run BEFORE
filtering.py exists, so collecting it currently fails on import -- that
failure is the expected "RED" state of this task.

--------------------------------------------------------------------------
Spec: itinerary/filtering.py must expose

    apply_filters(candidates, requirements, centre=None, max_detour_km=None)
        -> tuple[list[Candidate], list[dict]]

    candidates: list of itinerary.types.Candidate, each already carrying a
        `hours` attribute (a hours.WeeklyHours, or None/unattached).
    requirements: a TripRequirements (itinerary/types.py).
    centre / max_detour_km: optional (lat, lon) + km cap for a distance cut.
        Both must be given together for the distance rule to apply at all.

    Returns (kept, rejected) where rejected is a list of
    {"place_id": int, "reason": str} -- one entry per input candidate that
    did NOT survive, with a human-readable reason. No drop is ever silent:
    every candidate ends up in exactly one of the two lists.

    This stage only ever excludes for reasons that hold on EVERY day of the
    trip -- per-day timing is scheduling/validation's job, not this one's.

    Rules:
        1. Never-open: using requirements.day_windows and the weekday of
           each trip date, reject a candidate that has zero open minutes
           across every single day of the trip. hours_known is False (or
           hours is entirely unattached) must NEVER be rejected on this
           rule -- unknown hours read as schedulable.
        2. Cost: requirements.budget_level == "low" (the lowest band)
           rejects is_paid candidates. Every other band rejects nothing on
           cost.
        3. Distance: only applies when BOTH centre and max_detour_km are
           given; rejects candidates further than max_detour_km from centre
           (haversine). Either being None disables the rule entirely.
        4. must_see_ids are immune to the cost and distance rules -- never
           rejected by either. They are NOT immune to the never-open rule,
           but when a must-see is never open its rejection reason says
           plainly that it was explicitly requested but cannot be visited,
           so the UI can surface that instead of silently dropping it.

    Invariant asserted throughout: every input candidate ends up in exactly
    one of the two output lists.
        len(kept) + len(rejected) == len(candidates)
--------------------------------------------------------------------------
"""

from datetime import date, timedelta

import pytest

# This import is the RED failure: itinerary/filtering.py does not exist yet.
from itinerary.filtering import apply_filters
from itinerary.hours import build_weekly_hours
from itinerary.types import Area, Candidate, TripRequirements

MONDAY, TUESDAY, WEDNESDAY, THURSDAY, FRIDAY, SATURDAY, SUNDAY = range(7)

# A fixed 3-day trip: 2026-07-06 (Mon) .. 2026-07-08 (Wed), confirmed against
# the stdlib so the weekday math in the tests below isn't guesswork.
TRIP_START = "2026-07-06"
TRIP_END = "2026-07-08"
TRIP_WEEKDAYS = (MONDAY, TUESDAY, WEDNESDAY)
TRIP_DAY_WINDOWS = [("09:00", "18:00")] * 3


def _area():
    return Area(name="Testville", osm_type="relation", osm_id=1, bbox=(0.0, 1.0, 0.0, 1.0))


def _requirements(**overrides):
    base = dict(
        area=_area(),
        start_date=TRIP_START,
        end_date=TRIP_END,
        day_windows=list(TRIP_DAY_WINDOWS),
        budget_level="medium",
        must_see_ids=[],
        avoid_ids=[],
    )
    base.update(overrides)
    return TripRequirements(**base)


def _open_every_trip_day():
    # 09:00-17:00 every day of the week -- comfortably inside the
    # 09:00-18:00 day window on all three trip days.
    return build_weekly_hours(
        weekday_rows=[
            {"weekday": d, "opens": "09:00", "closes": "17:00", "closed": False}
            for d in range(7)
        ],
        opening_time=None,
        closing_time=None,
        is_24_hours=False,
        last_admission_minutes=None,
    )


def _closed_every_trip_day():
    # Explicitly closed on Monday/Tuesday/Wednesday (the trip's own days).
    # Other weekdays are open, which must not matter -- none of them fall
    # inside this trip.
    rows = [{"weekday": d, "opens": None, "closes": None, "closed": True} for d in TRIP_WEEKDAYS]
    rows += [
        {"weekday": d, "opens": "09:00", "closes": "17:00", "closed": False}
        for d in range(7)
        if d not in TRIP_WEEKDAYS
    ]
    return build_weekly_hours(
        weekday_rows=rows,
        opening_time=None,
        closing_time=None,
        is_24_hours=False,
        last_admission_minutes=None,
    )


def _open_only_on_wednesday():
    # Closed Monday and Tuesday, open Wednesday -- open on SOME but not all
    # trip days.
    rows = [
        {"weekday": MONDAY, "opens": None, "closes": None, "closed": True},
        {"weekday": TUESDAY, "opens": None, "closes": None, "closed": True},
        {"weekday": WEDNESDAY, "opens": "09:00", "closes": "17:00", "closed": False},
    ]
    return build_weekly_hours(
        weekday_rows=rows,
        opening_time=None,
        closing_time=None,
        is_24_hours=False,
        last_admission_minutes=None,
    )


def _unknown_hours():
    # Nothing on record at all -- hours_known is False.
    return build_weekly_hours(
        weekday_rows=[],
        opening_time=None,
        closing_time=None,
        is_24_hours=False,
        last_admission_minutes=None,
    )


def _candidate(place_id=1, hours=None, is_paid=False, lat=0.0, lon=0.0, name="Test Place"):
    return Candidate(
        place_id=place_id,
        name=name,
        lat=lat,
        lon=lon,
        is_paid=is_paid,
        hours=hours,
    )


def _ids(entries):
    return {e["place_id"] if isinstance(e, dict) else e.place_id for e in entries}


# --------------------------------------------------------------------------
# never-open (day-independent)
# --------------------------------------------------------------------------

def test_place_closed_on_every_trip_day_is_rejected():
    candidate = _candidate(place_id=1, hours=_closed_every_trip_day())

    kept, rejected = apply_filters([candidate], _requirements())

    assert kept == []
    assert _ids(rejected) == {1}
    assert "open" in rejected[0]["reason"].lower()


def test_place_closed_on_some_days_but_not_all_is_kept():
    candidate = _candidate(place_id=1, hours=_open_only_on_wednesday())

    kept, rejected = apply_filters([candidate], _requirements())

    assert _ids(kept) == {1}
    assert rejected == []


def test_hours_known_false_is_never_rejected_on_hours():
    candidate = _candidate(place_id=1, hours=_unknown_hours())

    kept, rejected = apply_filters([candidate], _requirements())

    assert _ids(kept) == {1}
    assert rejected == []


def test_unattached_hours_is_never_rejected_on_hours():
    # hours is None -- e.g. a candidate that hasn't been through enrichment
    # yet. Must read the same as "unknown", never crash or reject.
    candidate = _candidate(place_id=1, hours=None)

    kept, rejected = apply_filters([candidate], _requirements())

    assert _ids(kept) == {1}
    assert rejected == []


# --------------------------------------------------------------------------
# cost
# --------------------------------------------------------------------------

def test_free_budget_rejects_paid_candidates():
    candidate = _candidate(place_id=1, hours=_open_every_trip_day(), is_paid=True)

    kept, rejected = apply_filters([candidate], _requirements(budget_level="low"))

    assert kept == []
    assert _ids(rejected) == {1}
    reason = rejected[0]["reason"].lower()
    assert "paid" in reason or "medium" in reason or "cost" in reason


@pytest.mark.parametrize("budget_level", ["medium", "medium", "high", "medium"])
def test_other_budget_levels_do_not_reject_on_cost(budget_level):
    candidate = _candidate(place_id=1, hours=_open_every_trip_day(), is_paid=True)

    kept, rejected = apply_filters([candidate], _requirements(budget_level=budget_level))

    assert _ids(kept) == {1}
    assert rejected == []


# --------------------------------------------------------------------------
# distance
# --------------------------------------------------------------------------

def test_distance_filter_rejects_candidates_beyond_max_detour():
    near = _candidate(place_id=1, hours=_open_every_trip_day(), lat=0.0, lon=0.0)
    # Roughly 111 km per degree of latitude at the equator -- 1.0 degree is
    # comfortably outside a 5 km cap.
    far = _candidate(place_id=2, hours=_open_every_trip_day(), lat=1.0, lon=0.0)

    kept, rejected = apply_filters(
        [near, far], _requirements(), centre=(0.0, 0.0), max_detour_km=5.0)

    assert _ids(kept) == {1}
    assert _ids(rejected) == {2}
    assert "km" in rejected[0]["reason"].lower()


def test_distance_filter_is_skipped_when_centre_or_max_detour_is_none():
    far = _candidate(place_id=1, hours=_open_every_trip_day(), lat=1.0, lon=0.0)

    kept_no_centre, rejected_no_centre = apply_filters(
        [far], _requirements(), centre=None, max_detour_km=5.0)
    kept_no_cap, rejected_no_cap = apply_filters(
        [far], _requirements(), centre=(0.0, 0.0), max_detour_km=None)

    assert _ids(kept_no_centre) == {1}
    assert rejected_no_centre == []
    assert _ids(kept_no_cap) == {1}
    assert rejected_no_cap == []


# --------------------------------------------------------------------------
# must-see immunity
# --------------------------------------------------------------------------

def test_must_see_is_immune_to_the_cost_rule():
    candidate = _candidate(place_id=1, hours=_open_every_trip_day(), is_paid=True)
    reqs = _requirements(budget_level="low", must_see_ids=[1])

    kept, rejected = apply_filters([candidate], reqs)

    assert _ids(kept) == {1}
    assert rejected == []


def test_must_see_is_immune_to_the_distance_rule():
    far = _candidate(place_id=1, hours=_open_every_trip_day(), lat=1.0, lon=0.0)
    reqs = _requirements(must_see_ids=[1])

    kept, rejected = apply_filters(
        [far], reqs, centre=(0.0, 0.0), max_detour_km=5.0)

    assert _ids(kept) == {1}
    assert rejected == []


def test_must_see_that_is_never_open_is_still_surfaced_with_a_clear_reason():
    candidate = _candidate(place_id=1, hours=_closed_every_trip_day())
    reqs = _requirements(must_see_ids=[1])

    kept, rejected = apply_filters([candidate], reqs)

    assert kept == []
    assert _ids(rejected) == {1}
    reason = rejected[0]["reason"].lower()
    # Must plainly say it was explicitly requested but cannot be visited --
    # this is what lets the UI tell the traveller, rather than the must-see
    # just silently vanishing from the plan.
    assert "explicitly requested" in reason
    assert "cannot be visited" in reason


# --------------------------------------------------------------------------
# no silent losses
# --------------------------------------------------------------------------

def test_no_silent_losses_every_candidate_ends_up_somewhere():
    candidates = [
        _candidate(place_id=1, hours=_open_every_trip_day()),                       # kept
        _candidate(place_id=2, hours=_closed_every_trip_day()),                     # never open
        _candidate(place_id=3, hours=_open_every_trip_day(), is_paid=True),         # cost
        _candidate(place_id=4, hours=_open_every_trip_day(), lat=1.0, lon=0.0),     # distance
        _candidate(place_id=5, hours=_unknown_hours()),                            # kept (unknown)
        _candidate(place_id=6, hours=_closed_every_trip_day()),                     # must-see, never open
    ]
    reqs = _requirements(budget_level="low", must_see_ids=[6])

    kept, rejected = apply_filters(
        candidates, reqs, centre=(0.0, 0.0), max_detour_km=5.0)

    assert len(kept) + len(rejected) == len(candidates)
    assert _ids(kept) | _ids(rejected) == {1, 2, 3, 4, 5, 6}
    assert _ids(kept) & _ids(rejected) == set()
    assert all(e.get("reason") for e in rejected)
    assert _ids(kept) == {1, 5}
    assert _ids(rejected) == {2, 3, 4, 6}
