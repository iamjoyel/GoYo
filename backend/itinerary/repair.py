"""Fix a day that failed validation, where that's actually possible (Task C9).

validation.py only reports; it never repairs (see its module docstring for
why). This module is the "now what" that follows a non-empty violation
list: given the Day that scheduling.py built, the exact inputs that built
it, and a fresh list of violations from validation.validate_day, work down
a fixed ladder of increasingly drastic repairs until the day validates
clean or the ladder runs out.

THE LADDER, in order -- the first rung that measurably helps wins:

    1. reorder    move the problem stop to the front of the day and
                   rebuild via scheduling.build_day. Fixes anything that
                   depends on WHEN a stop is visited (closed_on_arrival,
                   an early outside_window).
    2. shorten     trim the stop's visit_minutes straight to a documented
                   floor and rebuild -- one jump, not a series of small
                   cuts (a round gets exactly one shot at each rung; see
                   _MIN_VISIT_MINUTES). Fixes anything that depends on how
                   LONG the visit runs (closes_before_departure) -- and
                   only that; shortening a visit can't change its arrival
                   time, so it is structurally powerless against
                   closed_on_arrival.
    3. substitute  swap the stop for the nearest comparable place from
                   `alternatives` (category match preferred, then
                   distance) and rebuild. For a place that's wrong no
                   matter when it's visited or for how long.
    4. drop        remove the stop and rebuild. Last resort.

A rung is judged empirically, not by asserting "kind X is fixed by rung
Y": every attempt rebuilds the whole day and re-runs validation.validate_day,
and the attempt is kept ONLY if it strictly reduces the day's HARD
violation count versus the count before that attempt. Hand-wiring
violation kind to rung would be brittle -- moving one stop can shift every
later leg's clock and touch violations that have nothing to do with that
stop -- so the acceptance rule below is the only thing this module trusts:

    never accept a rebuild that does not have STRICTLY FEWER hard
    violations than what it is replacing.

hours_unverified is soft, not hard (see validation.py) -- GoYo simply has
no hours on record for that place. Rebuilding around it would be inventing
a defect that isn't there, so a day with only soft violations (unverified
hours, pace, malformed timestamps) is left untouched: this module only
ever spends a rung on a HARD violation.

MUST-SEES (requirements.must_see_ids) are dropped only as an absolute last
resort: rung 4 for a must-see stop is reached only after rungs 1-3 have
all been tried and failed for that exact stop, and when it does fire the
log line says plainly that an explicitly requested place could not be
fitted -- silently losing something the traveller asked for is the one
outcome this module treats as worse than an imperfect day.

TERMINATION. Each round of the loop below claims exactly one place_id
into a "tried" set and never revisits it, so the loop can run at most
`len(ordered)` rounds before it runs out of place_ids to try -- plus a
small constant of slack (`_ROUND_SLACK`) for the rare case where a
substitution (rung 3) introduces a place_id from `alternatives` that
wasn't in the original `ordered` and itself turns out to need a rung.
The `for` loop is capped at exactly that bound, so a day that genuinely
cannot be fixed does not spin: it falls out of the loop and this module
returns the best day it found -- which may still carry hard violations --
together with whatever it logged along the way, rather than raising or
looping forever.

Never mutates `day` or `ordered`; always returns a freshly built Day (or,
when nothing could be improved, a deep copy of the original) plus a new
list -- callers that hold onto the originals must see them unchanged.

Pure module: no DB session, no main.py import, no third-party imports.
Standard library plus the sibling `scheduling`/`validation`/`types`
modules.
"""

from __future__ import annotations

import copy
import dataclasses
import math

from . import scheduling, validation
from .types import Candidate, Day, TripRequirements

_HARD = "hard"

# Rung 2's floor: a visit trimmed below this is a drive-by, not a visit --
# see the module docstring's ladder summary. Rung 2 jumps straight to this
# floor in a single attempt rather than trimming gradually: a round only
# gets ONE shot at each rung before moving on to the next (see the
# per-round structure in repair_day), so trimming by a fixed small step
# could exhaust the rung on a partial cut that was never going to be
# enough, and never get a second try. Going straight to the floor gives
# rung 2 the best -- and only -- chance it gets.
_MIN_VISIT_MINUTES = 20

# Termination slack -- see "TERMINATION" in the module docstring.
_ROUND_SLACK = 4

# Great-circle radius for the local haversine below -- every itinerary/
# module that needs distance keeps its own copy rather than importing
# main.py or each other (see scheduling.py's own comment to the same
# effect).
_EARTH_RADIUS_KM = 6371.0

# Short, human-readable clause naming WHY a stop is being touched, keyed by
# the validation.py "kind" that targeted it. Used only to phrase the log
# line -- the accept/reject decision itself never branches on kind (see the
# module docstring for why).
_REASON_BY_KIND = {
    "closed_on_arrival": "it was closed at the time you would have arrived",
    "closes_before_departure": "it would have closed before the visit was scheduled to end",
    "outside_window": "the leg fell outside the day's touring window",
    "time_reversal": "the schedule had gone out of order at that point",
}
_DEFAULT_REASON = "it did not validate cleanly"


def repair_day(
    day: Day,
    weekday: int,
    window: tuple[str, str],
    start_loc: dict,
    end_loc: dict | None,
    ordered: list[Candidate],
    requirements: TripRequirements,
    travel_fn,
    venue_fn,
    hours_by_place_id: dict[int, object],
    alternatives: list[Candidate] | None = None,
    pace_limit: int | None = None,
) -> tuple[Day, list[str]]:
    """Work down the ladder until `day` validates clean or the ladder runs
    out. Returns (repaired_day, repair_log); see the module docstring for
    the ladder, the acceptance rule, the must-see rule and the termination
    bound."""
    alternatives = list(alternatives) if alternatives else []
    log: list[str] = []

    violations = validation.validate_day(day, weekday, window, requirements, hours_by_place_id, pace_limit)
    if _hard_count(violations) == 0:
        # Nothing hard to fix -- including the case where the ONLY
        # violations are soft ones like hours_unverified, which this
        # module deliberately never spends a rung on (see module
        # docstring). Still return a fresh object, never the input itself.
        return copy.deepcopy(day), []

    must_see_ids = set(requirements.must_see_ids or [])
    date, day_index, weather = day.date, day.day_index, day.weather
    theme = day.theme

    working_day = day
    working_ordered = list(ordered)  # our own list -- `ordered` itself is never touched
    tried: set[int] = set()

    max_rounds = len(working_ordered) + _ROUND_SLACK
    for _round in range(max_rounds):
        current_violations = validation.validate_day(
            working_day, weekday, window, requirements, hours_by_place_id, pace_limit)
        hard = [v for v in current_violations if v["severity"] == _HARD]
        if not hard:
            break  # fully repaired

        target_id = _pick_target(hard, working_ordered, tried)
        if target_id is None:
            # Every remaining hard violation either has no place_id (a
            # travel/stay leg, say) or points at a place_id this module
            # already exhausted -- nothing left it can mechanically act
            # on, so stop rather than spin on violations it can't touch.
            break

        candidate = _find(working_ordered, target_id)
        reason = _describe(next(v["kind"] for v in hard if v["place_id"] == target_id))
        baseline_hard = len(hard)
        is_must_see = target_id in must_see_ids

        # Rung 1: reorder.
        result = _attempt(
            date, weekday, window, start_loc, end_loc,
            _try_reorder(working_ordered, target_id),
            requirements, travel_fn, venue_fn, hours_by_place_id, pace_limit,
            baseline_hard, day_index, weather, theme,
        )
        if result is not None:
            working_day, working_ordered = result
            log.append(f"moved {candidate.name} earlier -- {reason}")
            tried.add(target_id)
            continue

        # Rung 2: shorten.
        shortened = _try_shorten(working_ordered, target_id)
        result = _attempt(
            date, weekday, window, start_loc, end_loc, shortened,
            requirements, travel_fn, venue_fn, hours_by_place_id, pace_limit,
            baseline_hard, day_index, weather, theme,
        )
        if result is not None:
            working_day, working_ordered = result
            new_minutes = _find(working_ordered, target_id).visit_minutes
            log.append(
                f"shortened the visit to {candidate.name} to {new_minutes} minutes -- {reason}"
            )
            tried.add(target_id)
            continue

        # Rung 3: substitute.
        substituted, chosen = _try_substitute(working_ordered, target_id, alternatives)
        result = _attempt(
            date, weekday, window, start_loc, end_loc, substituted,
            requirements, travel_fn, venue_fn, hours_by_place_id, pace_limit,
            baseline_hard, day_index, weather, theme,
        )
        if result is not None:
            working_day, working_ordered = result
            log.append(
                f"substituted {chosen.name} for {candidate.name} -- {reason}, and reordering "
                "or shortening it did not fix that"
            )
            tried.add(target_id)
            continue

        # Rung 4: drop -- the last resort, and the only one that can lose
        # a must-see. Every earlier rung has already failed for this exact
        # stop by the time we get here.
        dropped = _try_drop(working_ordered, target_id)
        result = _attempt(
            date, weekday, window, start_loc, end_loc, dropped,
            requirements, travel_fn, venue_fn, hours_by_place_id, pace_limit,
            baseline_hard, day_index, weather, theme,
        )
        if result is not None:
            working_day, working_ordered = result
            if is_must_see:
                log.append(
                    f"could not fit {candidate.name!r}, which you explicitly asked for, anywhere "
                    "in the day -- dropped it as a last resort after reordering, shortening and "
                    "substitution all failed"
                )
            else:
                log.append(f"dropped {candidate.name} -- {reason}, and nothing else fixed it")

        # Whether or not the drop helped, this stop is done: either it's
        # fixed, or every rung has now been tried and failed for it and
        # retrying it next round would just repeat the same four dead
        # ends. Either way, claim its place_id so the loop keeps making
        # progress toward the round bound above.
        tried.add(target_id)

    result_day = working_day if working_day is not day else copy.deepcopy(day)
    return result_day, log


# --------------------------------------------------------------------------
# rung mechanics -- each returns a new `ordered` list (or None if the rung
# has nothing to try), never mutating the list or Candidates it was given.
# --------------------------------------------------------------------------

def _try_reorder(ordered: list[Candidate], place_id: int) -> list[Candidate] | None:
    """Move the target candidate to the very front of the day."""
    index = _index_of(ordered, place_id)
    if index is None or index == 0:
        return None  # not present, or already first -- nothing earlier to move to
    new_ordered = list(ordered)
    candidate = new_ordered.pop(index)
    new_ordered.insert(0, candidate)
    return new_ordered


def _try_shorten(ordered: list[Candidate], place_id: int) -> list[Candidate] | None:
    """Trim the target candidate's visit_minutes straight to the floor --
    see _MIN_VISIT_MINUTES for why this is a single jump, not a series of
    small steps."""
    index = _index_of(ordered, place_id)
    if index is None:
        return None
    candidate = ordered[index]
    if candidate.visit_minutes <= _MIN_VISIT_MINUTES:
        return None  # already at the floor -- nothing left to trim
    new_ordered = list(ordered)
    new_ordered[index] = dataclasses.replace(candidate, visit_minutes=_MIN_VISIT_MINUTES)
    return new_ordered


def _try_substitute(
    ordered: list[Candidate], place_id: int, alternatives: list[Candidate]
) -> tuple[list[Candidate] | None, Candidate | None]:
    """Swap the target candidate for the nearest comparable place in
    `alternatives`, preferring one that shares a category. Returns
    (new_ordered, chosen) or (None, None) when there is no usable
    alternative left."""
    index = _index_of(ordered, place_id)
    if index is None or not alternatives:
        return None, None
    problem = ordered[index]
    already_used = {c.place_id for c in ordered}
    pool = [alt for alt in alternatives if alt.place_id not in already_used]
    if not pool:
        return None, None

    def sort_key(alt: Candidate) -> tuple[int, float]:
        shares_category = bool(set(alt.category_names) & set(problem.category_names))
        distance_km = _haversine_km(problem.lat, problem.lon, alt.lat, alt.lon)
        # Category match is the primary key (0 sorts before 1); distance
        # only breaks ties within the same category-match tier -- matches
        # "nearest comparable candidate ... preferring one sharing a
        # category" from the task spec.
        return (0 if shares_category else 1, distance_km)

    chosen = min(pool, key=sort_key)
    new_ordered = list(ordered)
    new_ordered[index] = chosen
    return new_ordered, chosen


def _try_drop(ordered: list[Candidate], place_id: int) -> list[Candidate]:
    return [c for c in ordered if c.place_id != place_id]


# --------------------------------------------------------------------------
# rebuild + accept-only-if-strictly-better
# --------------------------------------------------------------------------

def _attempt(
    date: str, weekday: int, window: tuple[str, str], start_loc: dict, end_loc: dict | None,
    new_ordered: list[Candidate] | None, requirements: TripRequirements, travel_fn, venue_fn,
    hours_by_place_id: dict[int, object], pace_limit: int | None, baseline_hard: int,
    day_index: int, weather: object, theme: str | None = None,
) -> tuple[Day, list[Candidate]] | None:
    """Rebuild the day from `new_ordered` via scheduling.build_day and keep
    the result ONLY if it strictly reduces the hard-violation count versus
    `baseline_hard` -- the single rule every rung answers to (see the
    module docstring). `new_ordered=None` means the rung had nothing to
    try at all."""
    if new_ordered is None:
        return None
    candidate_day = scheduling.build_day(
        date, weekday, window, start_loc, end_loc, new_ordered, requirements, travel_fn, venue_fn,
    )
    # build_day has no idea which day of the trip it is or what weather was
    # already attached (see its own docstring on day_index) -- carry both
    # forward from the day being repaired rather than silently resetting them.
    # theme is carried for the same reason day_index is: build_day does not
    # know where the day sits in the trip or what it is called, so a repaired
    # day would silently lose its district name.
    candidate_day = dataclasses.replace(
        candidate_day, day_index=day_index, weather=weather, theme=theme)
    candidate_violations = validation.validate_day(
        candidate_day, weekday, window, requirements, hours_by_place_id, pace_limit)
    if _hard_count(candidate_violations) < baseline_hard:
        return candidate_day, new_ordered
    return None


# --------------------------------------------------------------------------
# shared helpers
# --------------------------------------------------------------------------

def _hard_count(violations: list[dict]) -> int:
    return sum(1 for v in violations if v["severity"] == _HARD)


def _pick_target(hard_violations: list[dict], ordered: list[Candidate], tried: set[int]) -> int | None:
    """The place_id of the first hard violation that names a stop still in
    `ordered` and not yet given up on. Violation order follows leg order
    (validate_day walks the day chronologically), so this addresses
    problems in the order the traveller would hit them."""
    ordered_place_ids = {c.place_id for c in ordered}
    for violation in hard_violations:
        place_id = violation["place_id"]
        if place_id is not None and place_id in ordered_place_ids and place_id not in tried:
            return place_id
    return None


def _index_of(ordered: list[Candidate], place_id: int) -> int | None:
    for index, candidate in enumerate(ordered):
        if candidate.place_id == place_id:
            return index
    return None


def _find(ordered: list[Candidate], place_id: int) -> Candidate | None:
    index = _index_of(ordered, place_id)
    return ordered[index] if index is not None else None


def _describe(kind: str) -> str:
    return _REASON_BY_KIND.get(kind, _DEFAULT_REASON)


def _haversine_km(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    dlat = math.radians(lat2 - lat1)
    dlon = math.radians(lon2 - lon1)
    a = (
        math.sin(dlat / 2) ** 2
        + math.cos(math.radians(lat1)) * math.cos(math.radians(lat2)) * math.sin(dlon / 2) ** 2
    )
    c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a))
    return _EARTH_RADIUS_KM * c
