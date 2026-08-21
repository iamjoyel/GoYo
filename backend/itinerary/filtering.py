"""Day-independent hard exclusions for the itinerary pipeline (Task C4, GREEN).

Filtering answers one narrow question: is there ANY day of this trip on
which a candidate could possibly work? It rejects only things that cannot
work no matter which day they land on -- never open at all during the
trip, priced above what a low-budget trip allows, or too far from the
trip's centre to be a reasonable detour. Anything that depends on WHICH
day a place is scheduled (does it fit between the previous and next stop,
does the visit finish before closing) is scoring/scheduling/validation's
job, not this stage's -- rejecting on that basis here would drop a place
that would have fit perfectly well on a different day.

Like the rest of `itinerary/`, this module takes the types defined in
itinerary/types.py and returns them unchanged; it does not import main.py,
FastAPI, SQLAlchemy or Pydantic (see itinerary/types.py's module
docstring). A candidate's `hours` is duck-typed as a `hours.WeeklyHours`
(is_open_at / open_minutes_in_window / hours_known) rather than imported,
so this module has no compile-time dependency on hours.py at all.
"""

from __future__ import annotations

import math
from datetime import date, timedelta

from .types import Candidate, TripRequirements

# Great-circle radius used for the haversine distance check below. Matches
# main.py's own `calculate_haversine_km`, but implemented locally --
# itinerary/ may not import main.py (see itinerary/types.py).
_EARTH_RADIUS_KM = 6371.0

# budget_level's full value set is enumerated in itinerary/requirements.py:
# {"low", "medium", "high"}. Cost filtering is a HARD
# exclusion only on the lowest ("low") band -- a trip that must cost
# nothing should never see a place that charges admission. Every other
# band, including "any", is deliberately left alone here: preferring a
# cheaper option among several paying ones is a ranking question for
# scoring, not a hard cut for filtering. Documented in this one place so
# the mapping never has to be reverse-engineered from behaviour.
_LOW_BUDGET_LEVEL = "low"


def apply_filters(
    candidates: list[Candidate],
    requirements: TripRequirements,
    centre: tuple[float, float] | None = None,
    max_detour_km: float | None = None,
) -> tuple[list[Candidate], list[dict]]:
    """Split `candidates` into survivors and explained day-independent drops.

    Returns (kept, rejected) where rejected is a list of
    {"place_id": int, "reason": str}. Every input candidate ends up in
    exactly one of the two lists -- no drop is ever silent.

    Rule precedence per candidate (first match wins; a candidate is only
    ever rejected once):
        1. never-open   -- zero open minutes on every trip day. Applies to
                            must-see places too, but with a reason that
                            says so plainly rather than a generic one.
        2. cost          -- only on the "low" budget_level; must-see is
                            immune.
        3. distance      -- only when both `centre` and `max_detour_km`
                            are given; must-see is immune.
    """
    kept: list[Candidate] = []
    rejected: list[dict] = []

    must_see = set(requirements.must_see_ids)
    trip_weekdays = _trip_weekdays(requirements.start_date, requirements.end_date)

    for candidate in candidates:
        is_must_see = candidate.place_id in must_see

        if _never_open_on_any_trip_day(candidate, trip_weekdays, requirements.day_windows):
            if is_must_see:
                # The traveller explicitly pinned this one -- it must never
                # just vanish from the plan. Saying so plainly here is what
                # lets the UI surface it instead of silently dropping it.
                reason = (
                    "this place was explicitly requested (must-see) but cannot be "
                    "visited -- it is never open on any day of the trip"
                )
            else:
                reason = "never open on any day of the trip"
            rejected.append({"place_id": candidate.place_id, "reason": reason})
            continue

        if not is_must_see and _fails_budget(candidate, requirements.budget_level):
            rejected.append({
                "place_id": candidate.place_id,
                "reason": (
                    f"this is a paid place, which does not fit a "
                    f"{requirements.budget_level!r} budget trip"
                ),
            })
            continue

        if not is_must_see and centre is not None and max_detour_km is not None:
            distance_km = _haversine_km(centre[0], centre[1], candidate.lat, candidate.lon)
            if distance_km > max_detour_km:
                rejected.append({
                    "place_id": candidate.place_id,
                    "reason": (
                        f"{distance_km:.1f} km from the trip centre exceeds the "
                        f"{max_detour_km:.1f} km max detour"
                    ),
                })
                continue

        kept.append(candidate)

    return kept, rejected


# --------------------------------------------------------------------------
# never-open
# --------------------------------------------------------------------------

def _trip_weekdays(start_date: str, end_date: str) -> list[int]:
    """Weekday (0=Monday..6=Sunday, matching hours.py) of each trip day.

    Position i here lines up with requirements.day_windows[i] -- both
    describe the trip's i-th day, start_date to end_date inclusive.
    """
    start = date.fromisoformat(start_date)
    end = date.fromisoformat(end_date)
    weekdays: list[int] = []
    current = start
    while current <= end:
        weekdays.append(current.weekday())
        current += timedelta(days=1)
    return weekdays


def _never_open_on_any_trip_day(
    candidate: Candidate,
    trip_weekdays: list[int],
    day_windows: list[tuple[str, str]],
) -> bool:
    """True only if the candidate has zero open minutes on EVERY trip day.

    Unknown hours (hours is unattached, or hours_known is False) must
    never be rejected here -- hours.py deliberately treats unknown as
    schedulable, and most GoYo places have no hours filled in at all.
    """
    hours = candidate.hours
    if hours is None or not getattr(hours, "hours_known", False):
        return False

    for weekday, window in zip(trip_weekdays, day_windows):
        start_minute = _parse_hhmm(window[0])
        end_minute = _parse_hhmm(window[1])
        if start_minute is None or end_minute is None:
            continue  # malformed window -- no evidence either way, skip it
        if hours.open_minutes_in_window(weekday, start_minute, end_minute) > 0:
            return False  # open on at least one trip day -- not a candidate for rejection

    return True


def _parse_hhmm(value: object) -> int | None:
    """Parse an "HH:MM" string into a 0..1439 minute-of-day, or None.

    day_windows normally arrives already validated by requirements.py, but
    this stage only ever receives a TripRequirements (tests build one by
    hand too) -- a malformed entry should read as "no evidence", not crash
    the whole filter.
    """
    if not isinstance(value, str):
        return None
    parts = value.split(":")
    if len(parts) != 2:
        return None
    try:
        hour, minute = int(parts[0]), int(parts[1])
    except ValueError:
        return None
    if not (0 <= hour <= 23 and 0 <= minute <= 59):
        return None
    return hour * 60 + minute


# --------------------------------------------------------------------------
# cost
# --------------------------------------------------------------------------

def _fails_budget(candidate: Candidate, budget_level: str) -> bool:
    return budget_level == _LOW_BUDGET_LEVEL and candidate.is_paid


# --------------------------------------------------------------------------
# distance
# --------------------------------------------------------------------------

def _haversine_km(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    """Great-circle distance between two points, in kilometres."""
    dlat = math.radians(lat2 - lat1)
    dlon = math.radians(lon2 - lon1)
    a = (
        math.sin(dlat / 2) ** 2
        + math.cos(math.radians(lat1)) * math.cos(math.radians(lat2)) * math.sin(dlon / 2) ** 2
    )
    c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a))
    return _EARTH_RADIUS_KM * c
