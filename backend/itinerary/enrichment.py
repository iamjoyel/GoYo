"""Attach per-candidate facts to discovery's output (Task C3, GREEN).

Discovery (`discovery.py`) decides which places are even eligible. It does
not know how long a visit takes, whether a place is open at the moment a
day plan would arrive, or how the weather that day suits it -- those are
all facts a LATER stage (filtering/scoring/scheduling) needs but that this
module is the one place that computes, so nothing downstream repeats the
work or reinvents the rule. Three facts, three helpers:

  - `candidate.hours`     -- via hours.build_weekly_hours(), including for a
                             place with no hours record at all (that reads
                             as "open, but unknown" -- hours.py's own rule,
                             not reinvented here).
  - `candidate.visit_minutes` -- the longest of the candidate's known
                             category durations, plus the trip's buffer.
  - `candidate.weather_by_date` -- per trip date, via weather.suitability().

MUTATE, NOT COPY: `enrich()` fills in fields on the SAME Candidate objects
it was given (`hours`/`visit_minutes` start as placeholders on the
dataclass -- see types.py -- and `weather_by_date` starts empty) and
returns the SAME list, in the SAME order. There is no independent "before"
state worth preserving here -- every field enrichment touches is a blank
this stage is responsible for filling -- and copying every candidate would
just be cost the rest of the pipeline (filtering, scoring, scheduling) has
no use for. Callers must not rely on the input list being left unenriched.

Pure module: no DB session, no main.py import, no third-party imports (see
itinerary/types.py's module docstring for why the whole package holds to
that rule). Standard library plus the sibling `hours`/`weather` modules.
"""

from __future__ import annotations

from datetime import date, timedelta

from . import hours as hours_module
from . import weather as weather_module
from .types import Candidate, TripRequirements

# Matches the legacy engine's fallback in main.py's run_itinerary_engine
# (`max(c.default_spending_minutes for c in pl.categories, default=60)`):
# a place with no categories, or none the caller told us a duration for,
# gets an ordinary hour rather than 0 minutes (which would make it free to
# schedule) or a crash.
_DEFAULT_VISIT_MINUTES = 60


def enrich(
    candidates: list[Candidate],
    requirements: TripRequirements,
    hours_by_place_id: dict[int, dict],
    category_minutes: dict[str, int],
    weather_by_date: dict[str, object],
) -> list[Candidate]:
    """Attach hours, visit_minutes and weather_by_date to every candidate.

    See the module docstring for the mutate-in-place contract: the returned
    list is `candidates` itself, same objects, same order.
    """
    trip_dates = _trip_dates(requirements)

    for candidate in candidates:
        candidate.hours = _build_hours(candidate, hours_by_place_id)
        candidate.visit_minutes = _visit_minutes(candidate, category_minutes, requirements)
        for iso_date in trip_dates:
            # .get(), not [] -- a date can be legitimately absent (outside
            # Open-Meteo's forecast horizon, or the whole fetch failed) and
            # that must still produce an entry, not a KeyError later.
            day_weather = weather_by_date.get(iso_date)
            candidate.weather_by_date[iso_date] = weather_module.suitability(
                candidate.category_names, day_weather
            )

    return candidates


def _trip_dates(requirements: TripRequirements) -> list[str]:
    """Every ISO date from start_date to end_date, inclusive.

    An end_date before start_date (a malformed request that should have
    been caught upstream by requirements.py) yields an empty list rather
    than raising -- this stage has no better answer for "which dates" than
    "none" in that case, and crashing here would be a worse failure mode
    than an itinerary with no weather data.
    """
    start = date.fromisoformat(requirements.start_date)
    end = date.fromisoformat(requirements.end_date)
    dates: list[str] = []
    current = start
    while current <= end:
        dates.append(current.isoformat())
        current += timedelta(days=1)
    return dates


def _build_hours(candidate: Candidate, hours_by_place_id: dict[int, dict]) -> hours_module.WeeklyHours:
    """Build this candidate's WeeklyHours, including when nothing is on record.

    A place absent from `hours_by_place_id` gets the same empty inputs a
    place with a genuinely blank hours record would -- build_weekly_hours
    already resolves that combination to "hours_known=False" (open, but
    unknown), which is exactly the right answer for "we never asked", so
    there is no second, separate "no data" path invented here.
    """
    record = hours_by_place_id.get(candidate.place_id)
    if record is None:
        record = {}
    return hours_module.build_weekly_hours(
        weekday_rows=record.get("weekday_rows") or [],
        opening_time=record.get("opening_time"),
        closing_time=record.get("closing_time"),
        is_24_hours=bool(record.get("is_24_hours", False)),
        last_admission_minutes=record.get("last_admission_minutes"),
    )


def _visit_minutes(
    candidate: Candidate,
    category_minutes: dict[str, int],
    requirements: TripRequirements,
) -> int:
    """The candidate's visit duration: longest known category, plus buffer.

    Only category names present in `category_minutes` count towards the
    max -- an unrecognized category name (present in the mapping's caller
    but not this one, or simply a typo an admin made) is skipped rather
    than treated as 0 (which would wrongly drag the max down) or raising.
    """
    # A figure measured for THIS place beats the category's average of many.
    # `avg_visit_minutes` starts as the category default anyway and moves
    # toward what visitors actually did, so preferring it is never worse --
    # it was computed and stored and then simply never read.
    if isinstance(candidate.place_visit_minutes, int) and candidate.place_visit_minutes > 0:
        return candidate.place_visit_minutes + requirements.extra_buffer_minutes

    known_durations = [
        category_minutes[name] for name in candidate.category_names if name in category_minutes
    ]
    base_minutes = max(known_durations) if known_durations else _DEFAULT_VISIT_MINUTES
    return base_minutes + requirements.extra_buffer_minutes
