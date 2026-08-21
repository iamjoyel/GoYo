"""Compose the whole pipeline into one trip plan (Task C10).

Every earlier task in `itinerary/` built one independently-testable stage.
This module is the only place that wires all of them together, in the
order the package's own `__init__.py` docstring lays out:

    requirements -> discovery -> enrichment -> filtering -> [per day:
    scoring -> routing -> scheduling -> validation -> repair] -> Plan

`plan_trip()` does not add new planning LOGIC of its own -- every decision
about which place is good, which day it belongs on, how a day's clock
works, or how to fix a broken day already belongs to one of the modules
above. What this module owns is composition: whose output feeds whose
input, what happens per day versus once for the whole trip, and bookkeeping
so nothing already-chosen for one day can be chosen again for another.

Several composition choices are this module's own, made because nothing
upstream decides them, and are documented at their point of use:

  - the day's start/end location, since TripRequirements (see types.py)
    carries one start_location/end_location for the WHOLE trip, not a
    per-day override the way main.py's DayPlanSchema does -- see
    `_resolve_locations`.
  - filtering's (centre, max_detour_km) pair, derived from the requested
    area's own bounding box rather than an invented constant -- see
    `_area_centre_and_max_detour_km`.
  - which candidates are even offered to which day, via
    routing.cluster_points -- see `_cluster_into_days`.
  - the default `travel_fn` used when the caller has no OSRM handle to
    inject -- see `_default_travel_fn`.

NO SILENT LOSSES. Every place discovery.discover() hands back as a
Candidate ends the run in exactly one of two places: scheduled as a
'spot' leg in some Day, or named in `Plan.unscheduled` with a reason. That
holds even for the production-today case of zero eligible places, which
must produce a valid, empty Plan -- not an exception (see the `num_days`
and empty-`kept` handling below).

Like the rest of `itinerary/`, this module may not import main.py,
FastAPI, SQLAlchemy or Pydantic -- standard library plus the sibling
`itinerary` modules only (see itinerary/types.py's module docstring).

KNOWN UPSTREAM SEAM (observed here, not fixed here -- see this task's own
instructions). scheduling.py's `_add_closing_stay` documents that the
day's mandatory "get back to start_loc/end_loc" closing travel+stay legs
are ALLOWED to push past the touring window ("the day always makes it
home, even if that pushes past the window"). validation.py's
`outside_window` check has no exception for those legs, though, and flags
an overrun closing leg as a HARD violation -- with `place_id=None`, since
a stay/travel leg never carries one. repair.py's `_pick_target` only ever
targets a violation whose `place_id` is present in `ordered`, so it skips
a `place_id=None` violation outright; when that is the day's ONLY hard
violation, `repair_day` logs nothing and returns the day UNCHANGED, still
carrying it. In other words: a trip whose end_location is far enough from
where touring naturally ends can produce a Plan with a Day that never
validates clean, and nothing in the pipeline as composed here can repair
it. This does not surface in this module's own tests (their end_locations
are always close to the touring cluster), but a real request with a
distant end_location (e.g. an airport) could hit it.
"""

from __future__ import annotations

import math
from datetime import date, timedelta
from typing import Callable

from . import discovery, enrichment, filtering, repair, routing, scheduling, scoring, validation
from .types import Area, Candidate, Day, Plan, TripRequirements

# Contract with the existing app -- itinerary/ may not import main.py, so
# this is a documented COPY of main.py's own `PACE_LIMITS`, not a
# reinvention. Do not let this drift from main.py's dict; if the app's
# mapping changes, this one must change with it.
PACE_LIMITS = {"relaxed": 3, "balanced": 5, "packed": 7}

# main.py's own two PACE_LIMITS.get(...) call sites both fall back to 7
# (packed) for a pace value the map doesn't recognise -- matched here for
# the same reason enum fields fall back rather than raise throughout
# itinerary/ (see requirements.py's module docstring): an unrecognised
# pace must still produce a plan, not a 500.
_PACE_FALLBACK = 7

# Used only when the caller has no real travel_fn (OSRM lives in main.py,
# which this package may not import) -- see _default_travel_fn.
_DEFAULT_TRAVEL_SPEED_KMH = 30.0

_DEFAULT_DAY_WINDOW = ("09:00", "18:00")  # matches requirements.py's own default

# Great-circle radius -- every itinerary/ module that needs distance keeps
# its own copy rather than importing main.py or each other (see
# itinerary/types.py's module docstring, and scoring.py/routing.py/
# scheduling.py/repair.py/filtering.py's own identical comments).
_EARTH_RADIUS_KM = 6371.0


def plan_trip(
    requirements: TripRequirements,
    place_rows: list[dict],
    hours_by_place_id: dict[int, dict],
    category_minutes: dict[str, int],
    is_inside: Callable[[float, float], bool] | None = None,
    travel_fn=None,
    venue_fn=None,
    weather_by_date: dict[str, object] | None = None,
) -> Plan:
    """Run the full pipeline and return a `Plan`.

    See the module docstring for the stage order and for which composition
    choices belong to this function rather than to an earlier stage.
    """
    travel_fn = travel_fn or _default_travel_fn
    weather_by_date = weather_by_date or {}

    candidates, excluded = discovery.discover(place_rows, requirements, is_inside)
    candidates = enrichment.enrich(
        candidates, requirements, hours_by_place_id, category_minutes, weather_by_date)

    # validation.py and repair.py expect `hours_by_place_id` values to be
    # WeeklyHours-like OBJECTS (is_open_at / open_minutes_in_window /
    # hours_known), whereas THIS function's own `hours_by_place_id`
    # parameter -- like enrichment.enrich's -- holds raw DB-shaped hours
    # RECORDS (dicts). Those are two different shapes behind the same
    # parameter name in two different stages. Rather than parse the raw
    # records a second time, this reuses the WeeklyHours objects
    # enrichment already built and attached to `candidate.hours` -- one
    # parse, one source of truth.
    hours_lookup = {c.place_id: c.hours for c in candidates}

    centre, max_detour_km = _area_centre_and_max_detour_km(requirements.area)
    kept, rejected = filtering.apply_filters(candidates, requirements, centre, max_detour_km)

    unscheduled: list[dict] = list(excluded) + list(rejected)
    repairs: list[str] = []
    days: list[Day] = []

    trip_dates = _trip_dates(requirements)
    num_days = len(trip_dates)
    start_loc, final_end_loc = _resolve_locations(requirements, centre)

    if num_days == 0:
        # A malformed end_date-before-start_date TripRequirements (normally
        # caught by requirements.py before this function ever sees it, but
        # this function does not re-validate its input) has no day to put
        # anything on -- every kept candidate is explained, not dropped.
        for candidate in kept:
            unscheduled.append({
                "place_id": candidate.place_id,
                "reason": "trip has no days to schedule (end_date is not after start_date)",
            })
        return Plan(schema_version=2, days=days, unscheduled=unscheduled, repairs=repairs,
                    summary=_summary(days, num_days))

    pace_limit = PACE_LIMITS.get(requirements.pace, _PACE_FALLBACK)
    day_buckets = _cluster_into_days(kept, num_days)

    # The single pool every day draws from and permanently removes from --
    # this, plus the reconciliation after each day's repair below, is what
    # guarantees no place is ever scheduled on two different days.
    remaining_by_place_id: dict[int, Candidate] = {c.place_id: c for c in kept}

    for day_index in range(num_days):
        date_str = trip_dates[day_index]
        weekday = date.fromisoformat(date_str).weekday()
        window = (
            requirements.day_windows[day_index]
            if day_index < len(requirements.day_windows)
            else _DEFAULT_DAY_WINDOW
        )
        # Every day starts (and, except the last, ends) at the same place --
        # see _resolve_locations for why.
        end_loc = final_end_loc if day_index == num_days - 1 else start_loc

        # Only offer this day the candidates its own geographic cluster was
        # assigned AND that no earlier day has already claimed.
        day_pool = [c for c in day_buckets[day_index] if c.place_id in remaining_by_place_id]

        chosen: list[Candidate] = []
        context = scoring.ScoreContext(
            date=date_str, weekday=weekday, window=window,
            origin=(start_loc["lat"], start_loc["lon"]), chosen=chosen,
        )
        _select_day_candidates(day_pool, requirements, context, pace_limit)
        for candidate in chosen:
            del remaining_by_place_id[candidate.place_id]

        if chosen:
            order_indices = routing.order_route(
                points=[(c.lat, c.lon) for c in chosen],
                start=(start_loc["lat"], start_loc["lon"]),
                end=(end_loc["lat"], end_loc["lon"]),
            )
            ordered = [chosen[i] for i in order_indices]
        else:
            ordered = []

        day = scheduling.build_day(
            date_str, weekday, window, start_loc, end_loc, ordered, requirements, travel_fn, venue_fn,
        )
        # build_day has no idea where it sits in a multi-day trip (see its
        # own docstring) -- this is the assembler it told callers to expect.
        day.day_index = day_index

        violations = validation.validate_day(day, weekday, window, requirements, hours_lookup, pace_limit)
        hard_present = any(v["severity"] == "hard" for v in violations)

        if hard_present:
            # Offer repair whatever this trip still has spare -- a stop
            # from a DIFFERENT day's cluster that hasn't been reached yet
            # is a perfectly good substitute candidate, not off-limits.
            alternatives_pool = list(remaining_by_place_id.values())
            day, log = repair.repair_day(
                day, weekday, window, start_loc, end_loc, ordered, requirements,
                travel_fn, venue_fn, hours_lookup, alternatives=alternatives_pool, pace_limit=pace_limit,
            )
            if log:
                repairs.extend(f"day {day_index + 1} ({date_str}): {line}" for line in log)

        final_spot_ids = {leg.place_id for leg in day.legs if leg.kind == "spot"}
        ordered_ids = {c.place_id for c in ordered}

        # A rung-3 substitution during repair can pull a candidate id that
        # was never in `ordered` (it came from alternatives_pool instead) --
        # claim it now so a later day can't schedule it too.
        for new_id in final_spot_ids - ordered_ids:
            remaining_by_place_id.pop(new_id, None)

        for candidate in ordered:
            if candidate.place_id in final_spot_ids:
                continue
            reason = (
                f"removed while repairing {date_str}'s plan -- see repairs for why"
                if hard_present else
                f"no time left in the {date_str} touring window"
            )
            unscheduled.append({"place_id": candidate.place_id, "reason": reason})

        days.append(day)

    # Everything still in the pool was never even attempted -- its day's
    # cluster filled up under the pace limit before reaching it (the
    # ordinary case for a trip with more good places than time), or its
    # cluster was one of the empty pads _cluster_into_days added. Either
    # way, no-silent-losses means it still gets a reason.
    for candidate in remaining_by_place_id.values():
        unscheduled.append({
            "place_id": candidate.place_id,
            "reason": "not selected for any day -- exceeded the trip's pace limit",
        })

    return Plan(
        schema_version=2, days=days, unscheduled=unscheduled, repairs=repairs,
        summary=_summary(days, num_days),
    )


# --------------------------------------------------------------------------
# per-day candidate selection
# --------------------------------------------------------------------------

def _select_day_candidates(
    pool: list[Candidate], requirements: TripRequirements, context: scoring.ScoreContext, pace_limit: int,
) -> None:
    """Greedily fill `context.chosen` (mutated in place) with the best of
    `pool`, up to `pace_limit` picks.

    Rescores every remaining candidate on every pick, rather than sorting
    the pool once -- scoring.py's uniqueness factor reads `context.chosen`
    (see ScoreContext's own docstring: "Calling it once per (candidate,
    day) pair as the day is built up is what lets context.chosen do its
    job"), so an unpicked candidate's score can genuinely change once its
    neighbours in the pool are claimed by earlier picks this same day.
    """
    remaining = list(pool)
    while remaining and len(context.chosen) < pace_limit:
        scored = [scoring.score(c, requirements, context) for c in remaining]
        best = max(scored, key=lambda sc: sc.score)
        context.chosen.append(best.candidate)
        remaining = [c for c in remaining if c.place_id != best.candidate.place_id]


# --------------------------------------------------------------------------
# geographic day clustering
# --------------------------------------------------------------------------

def _cluster_into_days(kept: list[Candidate], num_days: int) -> list[list[Candidate]]:
    """Split `kept` into `num_days` geographically-coherent buckets, one
    per trip day, via routing.cluster_points.

    cluster_points's own contract is "at most k clusters, never padded to
    exactly k" (see its docstring) -- when there are fewer distinct
    clusters than trip days (typically because there are fewer eligible
    places than days), this pads the remainder with empty buckets rather
    than making two days compete for the same cluster, which would defeat
    the whole point of clustering by day.
    """
    kept_list = list(kept)
    points = [(c.lat, c.lon) for c in kept_list]
    clusters = routing.cluster_points(points, num_days)
    buckets = [[kept_list[i] for i in cluster] for cluster in clusters]
    while len(buckets) < num_days:
        buckets.append([])
    return buckets


# --------------------------------------------------------------------------
# area centre / max detour, for filtering.apply_filters
# --------------------------------------------------------------------------

def _area_centre_and_max_detour_km(area: Area) -> tuple[tuple[float, float], float]:
    """The requested area's bbox midpoint, and a max_detour_km derived
    from the bbox's own extent rather than an invented constant.

    max_detour_km is the distance from the bbox's centre out to its own
    far (north, east) corner -- the bbox's circumscribing radius. Any
    place actually within the requested area's bounding box is, by
    definition, no farther than this from the centre, so this can never
    reject a place genuinely inside the requested area for being spread
    out. It only ever catches a candidate discovery let through despite
    lying outside the bbox altogether -- e.g. is_inside=None (no boundary
    check at all), or a real area polygon looser than its own bbox.
    """
    south, north, west, east = area.bbox
    centre = ((south + north) / 2.0, (west + east) / 2.0)
    max_detour_km = _haversine_km(centre[0], centre[1], north, east)
    return centre, max_detour_km


# --------------------------------------------------------------------------
# start / end locations
# --------------------------------------------------------------------------

def _resolve_locations(
    requirements: TripRequirements, centre: tuple[float, float],
) -> tuple[dict, dict]:
    """Where every day starts, and where the trip's LAST day ends.

    TripRequirements (types.py) carries one start_location/end_location
    for the whole trip -- there is no per-day override in this pipeline's
    request shape the way main.py's DayPlanSchema has. This mirrors the
    legacy engine's own documented convention instead (see main.py's
    ItineraryBuildRequest.end_location: "Intermediate days still return to
    stay_location; only the trip's final day ends here"): every day both
    starts AND ends at start_location, except the trip's last day, which
    ends at end_location when one was actually given.

    A missing or invalid start_location -- the common case today, since
    most trips are built without one -- falls back to the requested area's
    own centre, so scheduling.build_day always has real 'lat'/'lon' keys
    to work with instead of raising a KeyError over a location nobody set.
    """
    start_loc = _coerce_location(
        requirements.start_location, centre, f"{requirements.area.name} (start)")

    if _has_valid_coords(requirements.end_location):
        end_loc = dict(requirements.end_location)
        end_loc.setdefault("name", f"{requirements.area.name} (end)")
    else:
        end_loc = start_loc

    return start_loc, end_loc


def _coerce_location(raw: object, centre: tuple[float, float], default_name: str) -> dict:
    if _has_valid_coords(raw):
        loc = dict(raw)
        loc.setdefault("name", default_name)
        return loc
    return {"name": default_name, "lat": centre[0], "lon": centre[1]}


def _has_valid_coords(raw: object) -> bool:
    return (
        isinstance(raw, dict)
        and _is_finite_number(raw.get("lat"))
        and _is_finite_number(raw.get("lon"))
    )


def _is_finite_number(value: object) -> bool:
    if isinstance(value, bool):  # bool is a subclass of int -- reject explicitly
        return False
    if not isinstance(value, (int, float)):
        return False
    return math.isfinite(value)


# --------------------------------------------------------------------------
# default travel_fn -- used when the caller has no OSRM handle to inject
# --------------------------------------------------------------------------

def _default_travel_fn(from_lat: float, from_lon: float, to_lat: float, to_lon: float, mode: str):
    """Straight-line haversine estimate at a fixed, documented average
    speed of 30 km/h.

    Real travel time comes from OSRM, which lives in main.py and this
    package may not import (see itinerary/types.py's module docstring) --
    so `travel_fn` is always an injected dependency (see scheduling.py's
    own module docstring), and this is only the fallback used when the
    caller passes none, so the pipeline stays testable/functional without
    OSRM. It is deliberately NOT mode-aware: a fallback that only exists
    for when the real router is unavailable has no business pretending to
    know the difference between driving and walking speeds.
    """
    del mode  # documented limitation -- see the docstring above
    distance_km = _haversine_km(from_lat, from_lon, to_lat, to_lon)
    minutes = (distance_km / _DEFAULT_TRAVEL_SPEED_KMH) * 60.0
    return distance_km, minutes


# --------------------------------------------------------------------------
# summary totals
# --------------------------------------------------------------------------

def _summary(days: list[Day], num_days: int) -> dict:
    spots_scheduled = 0
    total_distance_km = 0.0
    total_travel_minutes = 0
    for day in days:
        spots, distance_km, travel_minutes = _day_totals(day)
        spots_scheduled += spots
        total_distance_km += distance_km
        total_travel_minutes += travel_minutes
    return {
        "num_days": num_days,
        "spots_scheduled": spots_scheduled,
        "total_distance_km": round(total_distance_km, 1),
        "total_travel_minutes": total_travel_minutes,
    }


def _day_totals(day: Day) -> tuple[int, float, int]:
    """(spot leg count, travel km, travel minutes) for one already-built day.

    `Leg` does not carry travel_fn's raw distance figure -- scheduling.py
    only keeps a human-readable copy of it in the travel leg's `note`
    string (see scheduling.py's build_day) -- so distance here is measured
    directly between consecutive leg positions with this module's own
    haversine, the same "keep a private copy" convention every other
    itinerary/ stage already follows. `duration_minutes` needs no such
    re-derivation: scheduling.py already stores the real travel minutes
    on every travel Leg.
    """
    spot_count = 0
    distance_km = 0.0
    travel_minutes = 0
    prev: tuple[float, float] | None = None
    for leg in day.legs:
        if leg.kind == "spot":
            spot_count += 1
        elif leg.kind == "travel":
            travel_minutes += leg.duration_minutes
            if prev is not None:
                distance_km += _haversine_km(prev[0], prev[1], leg.lat, leg.lon)
        prev = (leg.lat, leg.lon)
    return spot_count, distance_km, travel_minutes


# --------------------------------------------------------------------------
# shared helpers
# --------------------------------------------------------------------------

def _trip_dates(requirements: TripRequirements) -> list[str]:
    """Every ISO date from start_date to end_date, inclusive.

    Mirrors enrichment.py's own private `_trip_dates` -- each itinerary/
    stage that needs "every date of the trip" keeps its own copy rather
    than importing another stage's private helper (see this module's own
    repeated haversine copy, and itinerary/types.py's module docstring for
    why the whole package holds to "no cross-stage private imports").
    """
    start = date.fromisoformat(requirements.start_date)
    end = date.fromisoformat(requirements.end_date)
    dates: list[str] = []
    current = start
    while current <= end:
        dates.append(current.isoformat())
        current += timedelta(days=1)
    return dates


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
