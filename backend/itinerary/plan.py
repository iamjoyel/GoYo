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

  - the day's start/end location: TripRequirements.day_locations (see
    types.py) carries an optional per-day override, one entry per day,
    mirroring main.py's own DayPlanSchema. A day with no override -- the
    common case -- falls back to the whole-trip convention: every day
    starts AND ends at start_location, except the trip's last day, which
    ends at end_location when one was given. See `_resolve_locations` for
    the whole-trip fallback and `_resolve_day_locations` for how a day's
    override, if any, is layered on top of it.
  - filtering's (centre, max_detour_km) pair, derived from the requested
    area's own bounding box rather than an invented constant -- see
    `_area_centre_and_max_detour_km`.
  - which candidates are even offered to which day, via
    routing.cluster_points -- see `_cluster_into_days`. When
    requirements.respect_order is set this whole step is skipped in favour
    of `_order_preserving_day_buckets`, which chunks the traveller's own
    must_see_ids order instead of re-clustering geographically.
  - the default `travel_fn` used when the caller has no OSRM handle to
    inject -- see `_default_travel_fn`.

RESPECT_ORDER. When requirements.respect_order is True, a traveller has
already put their spots in the order they want (e.g. a drag-reorder in the
app) and is asking only for the CLOCK to be recomputed around that order --
travel, buffers, meals, validation, repair. must_see_ids is the only
ordered list TripRequirements carries (see types.py), so it is also the
only place this mode reads order from: scoring, geographic clustering and
routing.order_route are all skipped, and a kept candidate that isn't in
must_see_ids takes no part in the trip -- see
`_order_preserving_day_buckets`. repair.py may still change that order if
a day is otherwise unfixable (repair.py's own rung 1 is exactly that); this
module cannot prevent repair.py from trying reorder before its other rungs
without editing repair.py, which the task forbids (see the REPORT this
task produced) -- so instead, whenever respect_order is set and repair ran,
this module compares the day's final stop order against what was asked
for and appends an explicit line to `Plan.repairs` if it changed, rather
than letting a silent reorder slip past the traveller.

NO SILENT LOSSES. Every place discovery.discover() hands back as a
Candidate ends the run in exactly one of two places: scheduled as a
'spot' leg in some Day, or named in `Plan.unscheduled` with a reason. That
holds even for the production-today case of zero eligible places, which
must produce a valid, empty Plan -- not an exception (see the `num_days`
and empty-`kept` handling below).

Like the rest of `itinerary/`, this module may not import main.py,
FastAPI, SQLAlchemy or Pydantic -- standard library plus the sibling
`itinerary` modules only (see itinerary/types.py's module docstring).

A NOTE ON LEGS THAT CARRY NO place_id. repair.py can only act on a
violation it can trace back to a stop in `ordered` -- it moves, shortens,
substitutes or drops a PLACE. A violation on a stay, travel or meal leg
has `place_id=None`, so repair skips it, and if that were reported as a
HARD violation the day would be returned still carrying it, with an empty
repair log and nothing telling the traveller. Both known cases are
therefore handled where they arise rather than left to repair:

  * the day's closing journey home is allowed to overrun the window
    (scheduling.py guarantees the day always gets back), so validation.py
    reports it softly as `late_return` -- information, not a defect.
  * a meal is only served if it FITS before the window closes; when it
    does not, scheduling.py skips it and says so in `Day.warnings`.

Anything else that produces a hard violation on a place_id-less leg would
be invisible to repair, so it belongs on that list too.
"""

from __future__ import annotations

import math
from datetime import date, timedelta
from typing import Callable

import dataclasses

from . import (composer, discovery, enrichment, expansion, filtering, needs, repair,
               routing, scheduling, scoring, validation)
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
    composer_impl=None,
    area_name_fn=None,
) -> Plan:
    """Run the full pipeline and return a `Plan`.

    See the module docstring for the stage order and for which composition
    choices belong to this function rather than to an earlier stage.

    `composer_impl` decides which places land on which day (composer.py).
    None means the deterministic one, which is the normal case and a
    perfectly good answer -- not a degraded mode.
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

    # Where an unanchored day starts and ends. The bbox midpoint is right for
    # measuring detours (its radius reaches every corner of the area) and wrong
    # as a place to stand: for "City of Edinburgh" it is in Colinton, 5.75 km
    # from the Grassmarket, and every trip drove in from there. The geocoder's
    # own point for the area is used when the client sent one.
    origin = requirements.area.centre if requirements.area.centre is not None else centre

    unscheduled: list[dict] = list(excluded) + list(rejected)
    repairs: list[str] = []
    days: list[Day] = []

    trip_dates = _trip_dates(requirements)
    num_days = len(trip_dates)
    default_start_loc, default_final_end_loc = _resolve_locations(requirements, origin)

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
        return Plan(schema_version=2, days=days,
                    unscheduled=_dedupe_unscheduled(unscheduled),
                    repairs=repairs, summary=_summary(days, num_days))

    pace_limit = PACE_LIMITS.get(requirements.pace, _PACE_FALLBACK)
    # One theme per day when a composer wrote them; all None otherwise. Never
    # invented from coordinates -- a caption dressed up as insight is worse
    # than no caption.
    day_themes: list[str | None] = [None] * num_days
    if requirements.respect_order:
        day_buckets, order_unscheduled = _order_preserving_day_buckets(
            kept, requirements, pace_limit, num_days)
        unscheduled.extend(order_unscheduled)
        # No composer runs on an edit, so the themes the traveller was already
        # shown come back from the request; without this an edit blanked them.
        # Only while the days themselves are kept: re-sliced days would carry
        # captions describing other places.
        if _keeps_day_assignment(requirements, num_days):
            day_themes = [
                requirements.day_themes[i] if i < len(requirements.day_themes) else None
                for i in range(num_days)
            ]
    else:
        # The composition seam: who decides which places land on which day.
        # Deterministic unless a model is configured, and deterministic again
        # the moment one misbehaves -- see composer.py.
        composed = (composer_impl or composer.DeterministicComposer(
            lambda cands, days_count, pace: _cluster_into_days(
                cands, days_count, pace, requirements.must_see_ids),
            name_fn=area_name_fn)
                    ).compose(kept, requirements, num_days, pace_limit)
        day_buckets = [day.candidates for day in composed.days]
        day_themes = [day.theme for day in composed.days]
        repairs.extend(composed.notes)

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
        # This day's own start/end: requirements.day_locations[day_index]
        # when the traveller gave one, else the whole-trip convention -- see
        # _resolve_day_locations.
        day_override = (
            requirements.day_locations[day_index]
            if day_index < len(requirements.day_locations)
            else None
        )
        start_loc, end_loc = _resolve_day_locations(
            day_override, day_index, num_days, default_start_loc, default_final_end_loc,
            origin, requirements.area.name,
        )

        # Only offer this day the candidates its own bucket was assigned
        # (geographic cluster, or -- under respect_order -- the trip's own
        # days, else its order chunked by pace_limit; see
        # _order_preserving_day_buckets)
        # AND that no earlier day has already claimed.
        day_pool = [c for c in day_buckets[day_index] if c.place_id in remaining_by_place_id]

        chosen: list[Candidate] = []
        # place_id -> why scoring picked it, carried to the finished legs below.
        day_reasons: dict[int, list[str]] = {}
        if requirements.respect_order:
            # The traveller's order is authoritative -- see the module
            # docstring's RESPECT_ORDER section. day_pool is already in
            # that order and already capped at pace_limit by the bucket
            # builder, so there is nothing to score or pick between.
            chosen = list(day_pool)
        else:
            context = scoring.ScoreContext(
                date=date_str, weekday=weekday, window=window,
                origin=(start_loc["lat"], start_loc["lon"]), chosen=chosen,
            )
            _select_day_candidates(day_pool, requirements, context, pace_limit, day_reasons)
        for candidate in chosen:
            del remaining_by_place_id[candidate.place_id]

        if not chosen:
            ordered = []
        elif requirements.respect_order:
            # No route optimization -- reordering for efficiency is exactly
            # what respect_order asks this module not to do.
            ordered = chosen
        else:
            order_indices = routing.order_route(
                points=[(c.lat, c.lon) for c in chosen],
                start=(start_loc["lat"], start_loc["lon"]),
                end=(end_loc["lat"], end_loc["lon"]),
            )
            ordered = [chosen[i] for i in order_indices]

        day = scheduling.build_day(
            date_str, weekday, window, start_loc, end_loc, ordered, requirements, travel_fn, venue_fn,
        )
        # Measure the day that was actually built, then spend whatever time
        # it has left over on the places already on it -- see expansion.py.
        # Deliberately BEFORE validate_day below, so a stretched visit that
        # now runs past a closing time is repair.py's to fix, exactly as any
        # other overrun would be.
        day = _expand_day(
            day, date_str, weekday, window, start_loc, end_loc, ordered,
            requirements, travel_fn, venue_fn, hours_lookup, pace_limit,
        )
        # build_day has no idea where it sits in a multi-day trip (see its
        # own docstring) -- this is the assembler it told callers to expect.
        day.day_index = day_index
        day.theme = day_themes[day_index] if day_index < len(day_themes) else None

        violations = validation.validate_day(day, weekday, window, requirements, hours_lookup, pace_limit)
        hard_present = any(v["severity"] == "hard" for v in violations)

        if hard_present:
            # Offer repair whatever this trip still has spare -- a stop
            # from a DIFFERENT day's cluster that hasn't been reached yet
            # is a perfectly good substitute candidate, not off-limits.
            alternatives_pool = list(remaining_by_place_id.values())
            pre_repair_order = [c.place_id for c in ordered]
            day, log = repair.repair_day(
                day, weekday, window, start_loc, end_loc, ordered, requirements,
                travel_fn, venue_fn, hours_lookup, alternatives=alternatives_pool, pace_limit=pace_limit,
            )
            if log:
                repairs.extend(f"day {day_index + 1} ({date_str}): {line}" for line in log)
            if requirements.respect_order:
                # repair.py's own rung 1 is "reorder" (see its module
                # docstring) and this module may not edit repair.py to make
                # that rung a last resort -- so instead of preventing a
                # reorder, this makes sure one is never silent when
                # respect_order asked to keep the traveller's order intact.
                final_order = [
                    leg.place_id for leg in day.legs
                    if leg.kind == "spot" and leg.place_id is not None
                ]
                if not _order_preserved(pre_repair_order, final_order):
                    repairs.append(
                        f"day {day_index + 1} ({date_str}): your chosen order could not be kept "
                        "as-is -- repair changed the visiting order to fix a violation nothing "
                        "else could resolve"
                    )

            # Repair rebuilds the day from the stops' BASELINE lengths, so it
            # throws the expansion away: a repaired day went back to finishing
            # at 13:31 inside a window running to 18:00, while its untouched
            # neighbours ran to 18:00. Spend the reclaimed time again on what
            # repair decided to keep.
            #
            # Kept only if it introduces no new hard violation -- repair has
            # just finished making this day legal, and expanding it again must
            # not be allowed to undo that.
            # _expand_day never returns a day with more hard violations than
            # it was given, so no second check is needed here.
            re_expanded = _expand_day(
                day, date_str, weekday, window, start_loc, end_loc, ordered,
                requirements, travel_fn, venue_fn, hours_lookup, pace_limit,
            )
            re_expanded.day_index = day.day_index
            re_expanded.theme = day.theme
            day = re_expanded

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

        for leg in day.legs:
            if leg.kind == "spot" and not leg.reasons:
                leg.reasons = list(day_reasons.get(leg.place_id, ()))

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

    summary = _summary(days, num_days)
    capacity_note = _unfilled_days_note(days, requirements)
    if capacity_note:
        summary["capacity_note"] = capacity_note
    # Every need the traveller stated, with what this plan could and could not
    # confirm about it (needs.py). Absent when they stated none.
    stated_needs = needs.summarise(requirements, days)
    if stated_needs:
        summary["needs"] = stated_needs

    plan = Plan(
        schema_version=2, days=days,
        unscheduled=_dedupe_unscheduled(unscheduled), repairs=repairs,
        summary=summary,
    )
    _as_prose(plan)
    return plan


def _as_prose(plan: Plan) -> None:
    """Turn this package's ASCII "--" into a real dash wherever a traveller
    reads it.

    "--" is the house style in comments and docstrings, and it leaked into the
    strings that reach the screen: the app joins a place to its reason with an
    em-dash, so a dropped must-see rendered as "Scott Monument — not selected
    for any day -- exceeded the trip's pace limit", with two different dashes
    doing the same job in one sentence.

    Done here, at the one point every string has to pass through, rather than
    in each of the fifteen literals that produce them -- which would leave the
    sixteenth to be written wrong later.
    """
    def prose(text):
        return text.replace(" -- ", " — ") if isinstance(text, str) else text

    plan.repairs[:] = [prose(line) for line in plan.repairs]
    for entry in plan.unscheduled:
        if isinstance(entry, dict) and "reason" in entry:
            entry["reason"] = prose(entry["reason"])
    if isinstance(plan.summary.get("capacity_note"), str):
        plan.summary["capacity_note"] = prose(plan.summary["capacity_note"])
    for day in plan.days:
        day.warnings[:] = [prose(line) for line in day.warnings]
        for leg in day.legs:
            leg.note = prose(leg.note)
            if leg.reasons:
                leg.reasons = [prose(r) for r in leg.reasons]


# --------------------------------------------------------------------------
# per-day candidate selection
# --------------------------------------------------------------------------

def _select_day_candidates(
    pool: list[Candidate], requirements: TripRequirements, context: scoring.ScoreContext, pace_limit: int,
    reasons_out: dict | None = None,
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
    must_see_ids = set(requirements.must_see_ids or ())
    while remaining and len(context.chosen) < pace_limit:
        # A place the traveller named is a CONSTRAINT, not a scoring bonus.
        # Weight alone could never guarantee it: in quick mode `must_see` is
        # worth 0.04, so on real data a requested place lost to a closer or
        # better-rated one it had never been asked to beat -- three saved
        # spots produced a trip with one of them on it. Requests are taken
        # first, ranked among themselves; everything else competes for what
        # is left. When there are more requests than the pace allows, the
        # ones that do not fit are reported, never dropped quietly.
        pending = [c for c in remaining if c.place_id in must_see_ids] or remaining
        scored = [scoring.score(c, requirements, context) for c in pending]
        best = max(scored, key=lambda sc: sc.score)
        context.chosen.append(best.candidate)
        # Keep WHY this one won. Candidate has no field for it and
        # scheduling builds its Legs from Candidates, so without capturing
        # it here the reasoning is lost between scoring and the plan the
        # traveller actually sees.
        if reasons_out is not None:
            reasons_out[best.candidate.place_id] = list(best.reasons)
        remaining = [c for c in remaining if c.place_id != best.candidate.place_id]


# --------------------------------------------------------------------------
# geographic day clustering
# --------------------------------------------------------------------------

def _cluster_into_days(
    kept: list[Candidate], num_days: int, pace_limit: int | None = None,
    must_see_ids: list[int] | None = None,
) -> list[list[Candidate]]:
    """Split `kept` into `num_days` geographically-coherent buckets, one
    per trip day, via routing.cluster_points.

    cluster_points's own contract is "at most k clusters, never padded to
    exactly k" (see its docstring) -- when there are fewer distinct
    clusters than trip days (typically because there are fewer eligible
    places than days), this pads the remainder with empty buckets rather
    than making two days compete for the same cluster, which would defeat
    the whole point of clustering by day.

    Clustering groups by POSITION and balances nothing, so a dense knot of
    places and a sparse one produce wildly uneven days: live data gave
    5 / 2 / 2 against a chosen pace of 5, and the two starved days finished
    hours early while places the traveller could have seen went unscheduled.
    When `pace_limit` is given, the buckets are rebalanced afterwards so no
    day sits below the traveller's chosen pace while another has spares.

    That is ALLOCATION, not filling: the set of places the trip visits does
    not change, only which day each one lands on. Filling leftover *time* is
    expansion.py's job, and it never adds a place.
    """
    kept_list = list(kept)
    points = [(c.lat, c.lon) for c in kept_list]
    clusters = routing.cluster_points(points, num_days)
    buckets = [[kept_list[i] for i in cluster] for cluster in clusters]
    while len(buckets) < num_days:
        buckets.append([])
    if pace_limit is not None and pace_limit > 0:
        _balance_day_buckets(buckets, pace_limit)
        _spread_repeated_categories(buckets, pace_limit)
        _rescue_crowded_must_sees(buckets, pace_limit, must_see_ids or [])
    return buckets


def _rescue_crowded_must_sees(
    buckets: list[list[Candidate]], pace_limit: int, must_see_ids: list[int],
) -> None:
    """Move a requested place out of a day that cannot fit it.

    Selection happens per day, from that day's bucket, so taking requests
    first only helps WITHIN a bucket. Six saved spots over three days kept
    only five: four landed in one day, which could seat three, while another
    day filled its spare slot with a place nobody had asked for.

    A surplus request moves to the nearest day with room, displacing that
    day's least-wanted OPTIONAL place if it is full. It never displaces
    another request, and it never grows a day beyond the traveller's pace.
    """
    wanted = set(must_see_ids)
    if not wanted or len(buckets) < 2:
        return

    for source, bucket in enumerate(buckets):
        # Whose requests exceed what this day can seat, worst first.
        surplus = [c for c in bucket if c.place_id in wanted][pace_limit:]
        for candidate in surplus:
            target = _day_with_room_for(buckets, source, wanted, pace_limit)
            if target is None:
                continue
            bucket.remove(candidate)
            if len(buckets[target]) >= pace_limit:
                # Drop that day's last optional place to make the seat.
                optional = [c for c in buckets[target] if c.place_id not in wanted]
                if not optional:
                    bucket.append(candidate)   # nothing to give: leave it be
                    continue
                buckets[target].remove(optional[-1])
            buckets[target].append(candidate)


def _day_with_room_for(
    buckets: list[list[Candidate]], source: int, wanted: set, pace_limit: int,
) -> int | None:
    """The nearest day that can seat one more request, or None.

    Nearest by centroid, so a rescued place stays as close to the day it was
    clustered into as the trip allows -- the whole point of clustering is that
    a day does not sprawl.
    """
    origin = _centroid(buckets[source])
    best: tuple[float, int] | None = None
    for index, bucket in enumerate(buckets):
        if index == source:
            continue
        requests_here = sum(1 for c in bucket if c.place_id in wanted)
        if requests_here >= pace_limit:
            continue          # already full of requests of its own
        centre = _centroid(bucket)
        distance = (0.0 if origin is None or centre is None
                    else _haversine_km(origin[0], origin[1], centre[0], centre[1]))
        if best is None or distance < best[0]:
            best = (distance, index)
    return best[1] if best else None


def _display_area_name(name: str) -> str:
    """The part of an area's name a traveller would actually say.

    An area's `name` is Nominatim's `display_name`, which is deliberately
    verbose so the search list can tell "Livingston, West Lothian" from
    "Livingston, Texas". That is the right string to CHOOSE from and the
    wrong one to live at the top of a trip: the start and return cards read
    "City of Edinburgh, Alba / Scotl..." -- an administrative path, truncated
    mid-word, where the traveller expects "City of Edinburgh".

    Takes the first component, and prefers the English side of Nominatim's
    bilingual "Gaelic / English" pairs, which it puts second.
    """
    if not isinstance(name, str):
        return name
    head = name.split(",")[0].strip()
    if " / " in head:
        head = head.split(" / ")[-1].strip()
    return head or name


def _unfilled_days_note(days: list[Day], requirements: TripRequirements) -> str | None:
    """Say plainly when the area has fewer days' worth of places than the
    traveller booked, or None when every day fills.

    The dates are never trimmed to match -- someone may have flights against
    them, and quietly returning a shorter trip than was asked for is the kind
    of silent override this pipeline does not do. Instead the plan says how
    many days actually fill, so a thin trip reads as information about the
    destination rather than as a broken app.

    Deliberately NOT in `repairs`: the app renders those under "Your plan was
    adjusted", and nothing was adjusted here -- the trip was always this
    size. Telling someone an edit happened that did not undermines the same
    card when it reports a real one. It rides in `summary` instead, a dict
    whose unknown keys older clients already ignore.
    """
    filled = sum(
        1 for day in days if any(leg.kind == "spot" for leg in day.legs)
    )
    if not days or filled >= len(days):
        return None

    empty = len(days) - filled
    if filled == 0:
        return (f"{_display_area_name(requirements.area.name)} has no spots to plan around yet -- "
                f"all {len(days)} days are left open.")
    day_word = "day" if filled == 1 else "days"
    empty_word = "day is" if empty == 1 else "days are"
    return (f"{_display_area_name(requirements.area.name)} has enough for {filled} {day_word} -- "
            f"the other {empty} {empty_word} left open.")


def _hhmm_to_minutes(value: str) -> int:
    hours, _, minutes = value.partition(":")
    return int(hours) * 60 + int(minutes)


# How many measure-and-rebuild rounds expansion gets. More than one is
# needed because rebuilding can CHANGE how much time is spendable: a day
# whose stops used to finish before lunch had the cursor jumped forward to
# the meal hour, and stretching the visits past that hour reclaims the jump.
# One pass left a day ending at 16:45 against an 18:00 window, with a blank
# hour on the timeline where the jump used to be. Three rounds converges on
# every fixture; the cap is what guarantees termination.
_EXPANSION_ROUNDS = 3

# Below this, another round is not worth rebuilding the day for -- a few
# spare minutes at the end of a nine-hour day is not something a traveller
# can tell apart from none.
_EXPANSION_CONVERGED_MINUTES = 5


def _day_surplus_minutes(day: Day, window: tuple[str, str]) -> int:
    """The gap between when this day actually ends and when it could."""
    if not day.legs:
        return 0
    window_start_min = _hhmm_to_minutes(window[0])
    window_end_min = _hhmm_to_minutes(window[1])
    day_end_min = _hhmm_to_minutes(day.legs[-1].departure_hhmm)
    return expansion.surplus_minutes(
        window_minutes=window_end_min - window_start_min,
        committed_minutes=day_end_min - window_start_min,
    )


# Far longer than any visit may reasonably run, so probing this far past a
# stop's arrival returns exactly the minutes left until it closes.
_CLOSING_PROBE_MINUTES = 24 * 60

# How many times a round halves its request before giving up on stretching.
_EXPANSION_BACKOFF_STEPS = 5


def _hard_violation_count(day: Day, weekday: int, window: tuple[str, str],
                          requirements: TripRequirements, hours_lookup: dict,
                          pace_limit: int | None) -> int:
    """How many hard violations a day still has. Used to check that spending
    a repaired day's reclaimed time did not undo the repair."""
    return sum(
        1 for v in validation.validate_day(
            day, weekday, window, requirements, hours_lookup, pace_limit)
        if v["severity"] == "hard"
    )


def _closing_ceilings(day: Day, weekday: int, hours_lookup: dict | None) -> dict:
    """How many minutes each stop on `day` has before its own closing time.

    A place is open when it is arrived at -- validation has the last word on
    that -- so the open minutes counted from arrival run unbroken up to
    closing, and probing a full day ahead measures exactly that gap.

    Places with no hours on record are left out entirely rather than given a
    ceiling of zero: most GoYo places have no hours filled in, and unknown
    hours must never read as "shut".
    """
    ceilings: dict[int, int] = {}
    if not hours_lookup:
        return ceilings
    for leg in day.legs:
        if leg.kind != "spot" or leg.place_id is None:
            continue
        hours = hours_lookup.get(leg.place_id)
        open_minutes_in_window = getattr(hours, "open_minutes_in_window", None)
        if not getattr(hours, "hours_known", False) or not callable(open_minutes_in_window):
            continue
        try:
            arrival = _hhmm_to_minutes(leg.arrival_hhmm)
            arrival_weekday = (weekday + arrival // (24 * 60)) % 7
            minute_of_day = arrival % (24 * 60)
            # The longest stay that is open for EVERY one of its minutes.
            # Simply asking how many minutes are open in the next 24 hours
            # counts tomorrow's opening hours as well, which handed a place
            # shutting at 10:30 a ceiling well past it.
            low, high = 0, _CLOSING_PROBE_MINUTES
            while low < high:
                probe = (low + high + 1) // 2
                if open_minutes_in_window(
                        arrival_weekday, minute_of_day, minute_of_day + probe) == probe:
                    low = probe
                else:
                    high = probe - 1
        except Exception:
            # An externally-supplied hours object that misbehaves costs this
            # stop its ceiling, never the trip.
            continue
        ceilings[leg.place_id] = low
    return ceilings


def _offer_leftover_as_free_time(
    day: Day, spend, date_str: str, weekday: int, window: tuple[str, str],
    start_loc: dict, end_loc: dict | None, ordered: list[Candidate],
    requirements: TripRequirements, travel_fn, venue_fn,
    hours_lookup: dict | None, pace_limit: int | None, baseline_hard: int,
) -> Day:
    """Name the time a fully-stretched day still cannot fill.

    Kept only if it costs nothing: a day that already ends at its window, or
    one where saying so would introduce a hard violation, is returned
    untouched.
    """
    leftover = _day_surplus_minutes(day, window)
    if leftover <= _EXPANSION_CONVERGED_MINUTES or spend is None:
        return day
    # A copy, not a mutation: `spend` belongs to _expand_day, and inflating
    # it here would survive even the rejected rebuild below.
    with_flex = dataclasses.replace(
        spend, flex_minutes=getattr(spend, "flex_minutes", 0) + leftover)
    with_free = scheduling.build_day(
        date_str, weekday, window, start_loc, end_loc, ordered,
        requirements, travel_fn, venue_fn, expansion=with_flex,
    )
    if _hard_violation_count(with_free, weekday, window, requirements,
                             hours_lookup or {}, pace_limit) > baseline_hard:
        return day
    return with_free


def _expand_day(day: Day, date_str: str, weekday: int, window: tuple[str, str],
                start_loc: dict, end_loc: dict | None, ordered: list[Candidate],
                requirements: TripRequirements, travel_fn, venue_fn,
                hours_lookup: dict | None = None,
                pace_limit: int | None = None) -> Day:
    """Spend the day's leftover time on the places already on it.

    A day that finished at 1:06pm inside a window running to 18:00 was not
    short of places -- it was short of a reason to stay anywhere longer. This
    measures the gap, hands it to expansion.py, rebuilds, and measures again,
    because rebuilding can reveal more spendable time than the first
    measurement could see: a day whose stops finished before lunch had its
    cursor jumped forward to the meal hour, and stretching the visits past
    that hour reclaims minutes the first measurement had already spent.

    Every round re-plans from the BASELINE visit lengths with a larger total
    surplus, never from the already-stretched ones -- each stop's reasonable
    maximum is defined against its own baseline, and stretching a stretched
    visit would compound past it.

    `fill_strategy="add_places"` opts out entirely: a traveller who would
    rather see more places than linger at fewer gets the unexpanded day, and
    the surplus shows up as the free time it always was.
    """
    if requirements.fill_strategy != "expand" or not day.legs:
        return day

    baseline_spots = [
        {"place_id": leg.place_id, "visit_minutes": leg.duration_minutes}
        for leg in day.legs
        if leg.kind == "spot" and leg.place_id is not None
    ]

    # What the day already had before any stretching. Expansion may leave it
    # no worse, never worse.
    baseline_hard = _hard_violation_count(
        day, weekday, window, requirements, hours_lookup or {}, pace_limit)

    last_accepted = None
    total_surplus = 0
    for _ in range(_EXPANSION_ROUNDS):
        surplus = _day_surplus_minutes(day, window)
        if surplus <= _EXPANSION_CONVERGED_MINUTES:
            break
        total_surplus += surplus
        # Recomputed every round, not once: stretching an earlier stop pushes
        # the later ones back, which shortens how much of their own opening
        # hours they still have left.
        ceilings = _closing_ceilings(day, weekday, hours_lookup)
        spots = [{**spot, "max_minutes": ceilings.get(spot["place_id"])}
                 for spot in baseline_spots]

        # Capping each stop at its OWN closing time is not enough: stretching
        # an early stop delays the ones after it, and a later stop can be
        # pushed past its opening hours by time spent somewhere else
        # entirely. Rather than abandon the whole expansion when that happens
        # -- which is what left a repaired Edinburgh day finishing at 13:31 --
        # ask for less time and try again, keeping the largest amount the day
        # can actually absorb.
        rebuilt = None
        accepted = None
        attempt = total_surplus
        for _ in range(_EXPANSION_BACKOFF_STEPS):
            spend = expansion.plan_expansion(
                spots=spots,
                surplus=attempt,
                include_meals=requirements.include_meals,
            )
            candidate_day = scheduling.build_day(
                date_str, weekday, window, start_loc, end_loc, ordered,
                requirements, travel_fn, venue_fn, expansion=spend,
            )
            if _hard_violation_count(candidate_day, weekday, window, requirements,
                                     hours_lookup or {}, pace_limit) <= baseline_hard:
                rebuilt, accepted = candidate_day, spend
                break
            attempt //= 2
            if attempt <= 0:
                break
        if rebuilt is None:
            # Nothing could be absorbed at any size this round -- every stop
            # is boxed in by its own hours. Stop stretching, but still let the
            # day account for the time below.
            break

        last_accepted = accepted
        stalled = _day_surplus_minutes(rebuilt, window) >= surplus
        day = rebuilt
        # A round that cannot improve on what it started with is where this
        # stops -- there is nothing left that lengthening a visit can reach.
        if stalled:
            break

    # Every stop at its ceiling, every break at its longest, the meal already
    # lengthened -- and the day STILL ends before its window does. What is
    # left cannot be spent on the places without breaking the rule that
    # nothing new may be added to fill time, so it is offered honestly as free
    # time rather than vanishing into a day that merely looks like it stopped
    # early.
    return _offer_leftover_as_free_time(
        day,
        last_accepted or expansion.plan_expansion(
            spots=baseline_spots, surplus=0,
            include_meals=requirements.include_meals),
        date_str, weekday, window, start_loc, end_loc, ordered,
        requirements, travel_fn, venue_fn, hours_lookup, pace_limit,
        baseline_hard)


def _centroid(bucket: list[Candidate]) -> tuple[float, float] | None:
    if not bucket:
        return None
    return (
        sum(c.lat for c in bucket) / len(bucket),
        sum(c.lon for c in bucket) / len(bucket),
    )


# ACCEPTED TRADE-OFF, decided deliberately: variety costs places.
#
# Moving a duplicate to a day it is not near adds roughly 12% more driving
# (91 -> 103 km on a three-day Edinburgh trip). Where days already run close
# to their window -- which Edinburgh's do -- that extra distance pushes
# places out with "no time left", taking a 13-stop trip down to 9 with zero
# repeated categories instead of four.
#
# That is the chosen behaviour, not a regression: a day of two mountain peaks
# is a worse day than a shorter, varied one. If you are here because a trip
# looks thin, do NOT weaken this to win the places back without asking --
# the ranking penalty in scoring.py alone gives about 13 places and 2
# repeats, and switching between them is a product decision.
#
# How many swaps the variety pass will make. Each trades a little geographic
# tightness for a more varied day, so it is bounded rather than run to
# exhaustion: a day of two mountain peaks is worth fixing, a day that drives
# across town to avoid a second photo spot is not.
_VARIETY_MOVES_PER_DAY = 2
_MIN_VARIETY_MOVES = 6


def _variety_move_budget(num_days: int) -> int:
    """How many swaps the variety pass gets, scaled to the trip's length.

    This was a flat 6, tuned on a three-day trip -- and a six-day trip has
    twice as many days to keep varied, so it ran out and left one day
    holding FOUR photo spots. The floor keeps the three-day behaviour (and
    its measured distance trade-off) exactly as it was.
    """
    return max(_MIN_VARIETY_MOVES, num_days * _VARIETY_MOVES_PER_DAY)

# How far outside a day's own footprint a traded-in place may sit, as a
# multiple of that day's radius. A day is a route: drag one stop in from
# across the city and the driving eats the window, so the rest of the day
# falls out with "no time left" -- which is exactly what happened when this
# was unbounded, turning a 13-stop trip into a 9-stop one. Variety is worth
# a short detour, never a day spent in the car.
_VARIETY_MAX_REACH = 1.6

# Floor for that radius, so a tightly packed day (all its places within a few
# hundred metres) can still trade with a near neighbour rather than being
# frozen by its own compactness.
_VARIETY_MIN_REACH_KM = 2.0


def _spread_repeated_categories(buckets: list[list[Candidate]], pace_limit: int) -> None:
    """Move a place to another day when its day already has its kind.

    Scoring prefers variety but cannot always deliver it: Salisbury Crags and
    Arthur's Seat sit in the same park, so clustering puts both in one day's
    bucket, and a day taking five from a bucket of five has no choice left to
    make. That is why this runs where the days are ALLOCATED, not where the
    candidates are scored.

    Allocation only -- the same places are visited either way, on different
    days. Bounded, geographic, and never over the traveller's pace: a
    duplicate moves to the nearest day that has room and does not already
    have its kind, and if there is no such day it simply stays. An area of
    nothing but mountain peaks still produces a trip.
    """
    budget = _variety_move_budget(len(buckets))
    moves = 0
    for source, bucket in enumerate(buckets):
        seen: set[str] = set()
        # Iterate a copy -- the list is mutated as duplicates leave.
        for candidate in list(bucket):
            names = set(candidate.category_names)
            if not names:
                continue
            if not names <= seen:          # brings something new -- keep it
                seen |= names
                continue
            if moves >= budget:
                return
            target = _variety_destination(buckets, source, names, pace_limit)
            if target is not None:
                bucket.remove(candidate)
                buckets[target].append(candidate)
                moves += 1
                continue

            # No day has room. Trade instead: hand the duplicate to another
            # day and take back something this day does not have. Sizes stay
            # put, so no day loses a stop to make another one varied.
            swap = _variety_swap(buckets, source, candidate, names, seen)
            if swap is None:
                # Nothing to trade. A doubled-up day beats dropping the place
                # or driving across town to avoid the repetition -- and some
                # areas genuinely are all one thing.
                seen |= names
                continue
            other, incoming = swap
            bucket.remove(candidate)
            buckets[other].remove(incoming)
            buckets[other].append(candidate)
            bucket.append(incoming)
            seen |= set(incoming.category_names)
            moves += 1


def _variety_swap(buckets: list[list[Candidate]], source: int,
                  candidate: Candidate, names: set[str],
                  seen: set[str]) -> tuple[int, Candidate] | None:
    """Trade a duplicate away for something this day is missing.

    The case this exists for: a day whose bucket holds exactly as many
    candidates as its pace allows, so every one of them is taken and no
    amount of scoring can avoid the repetition. Moving the duplicate out
    alone would cost the day a stop; trading keeps both days the same size.

    The partner must actually be an improvement for BOTH sides -- it brings
    something this day lacks, and the day receiving the duplicate does not
    already have its kind. Nearest partner wins, so a trade does not scatter
    a day across the map.
    """
    source_centre = _centroid(buckets[source])
    reach = _variety_reach(buckets[source], source_centre)
    best: tuple[float, int, Candidate] | None = None

    for index, bucket in enumerate(buckets):
        if index == source:
            continue
        # Sending it somewhere that already has its kind solves nothing.
        if any(names & set(other.category_names) for other in bucket):
            continue
        for other in bucket:
            incoming = set(other.category_names)
            # Only worth trading for something genuinely new to this day.
            if not incoming or incoming & seen:
                continue
            # Measured to the CANDIDATE, not to its bucket's centre. A day is
            # a route, not a region: trading for the far side of an otherwise
            # near bucket stretches the day until fewer stops fit in it, which
            # is how a varied trip ended up a shorter one.
            distance = (_haversine_km(source_centre[0], source_centre[1],
                                      other.lat, other.lon)
                        if source_centre is not None else 0.0)
            # Outside this day's reach the trade costs more than it buys.
            if distance > reach:
                continue
            if best is None or distance < best[0]:
                best = (distance, index, other)

    return (best[1], best[2]) if best else None


def _variety_reach(bucket: list[Candidate], centre: tuple[float, float] | None) -> float:
    """How far from a day's centre a traded-in place may sit."""
    if centre is None or not bucket:
        return _VARIETY_MIN_REACH_KM
    radius = max(
        _haversine_km(centre[0], centre[1], c.lat, c.lon) for c in bucket)
    return max(radius * _VARIETY_MAX_REACH, _VARIETY_MIN_REACH_KM)


def _category_load(bucket: list[Candidate], names: set[str]) -> int:
    """How many places in this day share any of `names`."""
    return sum(1 for c in bucket if names & set(c.category_names))


def _variety_destination(buckets: list[list[Candidate]], source: int,
                         names: set[str], pace_limit: int) -> int | None:
    """The nearest day with room that does not already have this kind."""
    source_centre = _centroid(buckets[source])
    best: tuple[float, int] | None = None
    for index, bucket in enumerate(buckets):
        if index == source or len(bucket) >= pace_limit:
            continue
        # Somewhere with LESS of this kind, not necessarily none of it.
        #
        # Requiring a destination free of the category made the pass useless
        # exactly when it was needed most: eleven of Edinburgh's places are
        # photo spots, so on a six-day trip every day already had one, no
        # destination ever qualified, and one day kept FOUR of them. Moving
        # to a day that has fewer still levels the trip out.
        if _category_load(bucket, names) + 1 >= _category_load(buckets[source], names):
            continue
        centre = _centroid(bucket)
        # An empty day is a perfect home for a duplicate and has no centre to
        # measure to -- take it straight away.
        if centre is None:
            return index
        distance = (_haversine_km(source_centre[0], source_centre[1],
                                  centre[0], centre[1])
                    if source_centre is not None else 0.0)
        if best is None or distance < best[0]:
            best = (distance, index)
    return best[1] if best else None


def _balance_day_buckets(buckets: list[list[Candidate]], pace_limit: int) -> None:
    """Even the buckets out, in place, without ever exceeding `pace_limit`.

    Two passes, both geographic so a rebalanced day still routes sensibly:

    1. Seed every EMPTY bucket from the fullest over-capacity one, taking the
       candidate farthest from that bucket's centre -- its outlier is the
       natural start of a separate day.
    2. While some bucket is over the pace and another is under it, move the
       candidate whose position is nearest to an under-filled bucket's centre.

    Both loops shrink the largest bucket or fill an empty one on every
    iteration, so both terminate. `pace_limit` is a ceiling throughout:
    "relaxed" has to keep meaning relaxed, so balancing never hands a day a
    fourth stop when the traveller asked for three.
    """
    centroids: list[tuple[float, float] | None] = [_centroid(b) for b in buckets]

    def _move(src: int, index: int, dst: int) -> None:
        buckets[dst].append(buckets[src].pop(index))
        centroids[src] = _centroid(buckets[src])
        centroids[dst] = _centroid(buckets[dst])

    # 1 -- give every empty day a starting point
    while True:
        empty = [i for i, b in enumerate(buckets) if not b]
        donors = [i for i, b in enumerate(buckets) if len(b) > 1]
        if not empty or not donors:
            break
        src = max(donors, key=lambda i: len(buckets[i]))
        centre = centroids[src]
        assert centre is not None  # donors are non-empty by construction
        far = max(
            range(len(buckets[src])),
            key=lambda idx: _haversine_km(
                buckets[src][idx].lat, buckets[src][idx].lon, centre[0], centre[1]),
        )
        _move(src, far, empty[0])

    # 2 -- level the rest
    while True:
        over = [i for i, b in enumerate(buckets) if len(b) > pace_limit]
        under = [i for i, b in enumerate(buckets) if len(b) < pace_limit]
        if not over or not under:
            break
        # src comes from `over` and `under` holds strictly smaller buckets,
        # so the two lists are disjoint by construction -- there is no
        # self-move to guard against.
        src = max(over, key=lambda i: len(buckets[i]))
        best: tuple[float, int, int] | None = None
        for dst in under:
            centre = centroids[dst]
            for idx, candidate in enumerate(buckets[src]):
                distance = (
                    _haversine_km(candidate.lat, candidate.lon, centre[0], centre[1])
                    if centre is not None else 0.0
                )
                if best is None or distance < best[0]:
                    best = (distance, dst, idx)
        if best is None:
            break
        _, dst, idx = best
        _move(src, idx, dst)


# --------------------------------------------------------------------------
# order-preserving day buckets, for requirements.respect_order
# --------------------------------------------------------------------------

def _dedupe_unscheduled(entries: list[dict]) -> list[dict]:
    """One entry per place, keeping the reason of the stage that rejected it first.

    A place can be turned away more than once on the way through the
    pipeline -- respect_order drops everything outside the chosen order, and
    the same place is then still sitting in the pool at the end and picks up
    a second "exceeded the trip's pace limit" entry. That made the list
    longer than the number of places that exist: a 25-spot area reported "36
    left out". The earliest reason is also the truest one, since it says why
    the place never got as far as the stage that rejected it again.
    """
    seen: set[int] = set()
    unique: list[dict] = []
    for entry in entries:
        place_id = entry.get("place_id")
        # A place DISCOVERED from open data carries a negative id
        # (knowledge_pipeline._approved_candidate_rows) and was never offered
        # to the traveller, so one that is not scheduled was not "left out".
        # Counting them reported "57 left out" for an area where GoYo has 25
        # places and 8 were scheduled. Dropped here, at the one point every
        # path builds this list through, rather than at each of the three
        # places that append to it.
        if isinstance(place_id, int) and place_id < 0:
            continue
        if place_id in seen:
            continue
        seen.add(place_id)
        unique.append(entry)
    return unique


def _keeps_day_assignment(requirements: TripRequirements, num_days: int) -> bool:
    """Whether an edited trip's own days (day_place_ids) still describe it.

    More day lists than days means the dates were shortened: the lists describe
    a trip that no longer exists, so the spots are re-sliced instead, which
    finds the dropped day's spots a place rather than losing them.
    """
    return any(requirements.day_place_ids) and len(requirements.day_place_ids) <= num_days


def _order_preserving_day_buckets(
    kept: list[Candidate], requirements: TripRequirements, pace_limit: int, num_days: int,
) -> tuple[list[list[Candidate]], list[dict]]:
    """The respect_order alternative to `_cluster_into_days`: no geographic
    clustering, no scoring -- day 1 gets the first `pace_limit` places in
    requirements.must_see_ids order, day 2 the next `pace_limit`, and so on.

    must_see_ids decides WHICH places take part, and their order (see
    types.py's respect_order docstring); day_place_ids, when sent, decides
    which day each one is on (below). A kept
    candidate that isn't in must_see_ids has no ordering information at
    all and takes no part in the trip -- returned here as an unscheduled
    entry (with a reason) rather than silently dropped, keeping plan_trip's
    own NO SILENT LOSSES rule (see the module docstring) intact.

    When requirements.day_place_ids carries the trip's own days (an edit of a
    trip that already has them), each day keeps its own places instead:
    slicing the flat list made removing one spot shift the first spot of
    every later day onto the day before, across town from its own cluster,
    where it was dropped for lack of time. A day is still capped at
    `pace_limit`; anything over the cap stays in plan_trip's pool and is
    reported by its end-of-plan pass like any other place that did not fit.

    Returns (day_buckets, unscheduled_entries) -- the caller extends its
    own `unscheduled` list with the second half exactly like every other
    unscheduled reason in this module.
    """
    kept_by_id = {c.place_id: c for c in kept}
    ordered_all = [kept_by_id[pid] for pid in requirements.must_see_ids if pid in kept_by_id]
    ordered_id_set = {c.place_id for c in ordered_all}

    unscheduled = [
        {
            "place_id": c.place_id,
            "reason": "respect_order is set -- only the places in your chosen order are scheduled",
        }
        for c in kept if c.place_id not in ordered_id_set
    ]

    buckets: list[list[Candidate]] = []
    if _keeps_day_assignment(requirements, num_days):
        for day_index in range(num_days):
            day_ids = (requirements.day_place_ids[day_index]
                       if day_index < len(requirements.day_place_ids) else [])
            day = [kept_by_id[pid] for pid in day_ids if pid in ordered_id_set]
            buckets.append(day[:pace_limit])
        return buckets, unscheduled

    for day_index in range(num_days):
        start = day_index * pace_limit
        buckets.append(ordered_all[start:start + pace_limit])
    return buckets, unscheduled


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
    """The WHOLE-TRIP default: where every day starts absent an override,
    and where the trip's LAST day ends absent one.

    TripRequirements (types.py) carries one start_location/end_location for
    the whole trip, plus an optional per-day override list
    (day_locations -- see `_resolve_day_locations`, which layers that
    override on top of what this function returns). This function alone
    mirrors the legacy engine's own documented convention for the
    no-override case (see main.py's ItineraryBuildRequest.end_location:
    "Intermediate days still return to stay_location; only the trip's
    final day ends here"): every day both starts AND ends at
    start_location, except the trip's last day, which ends at end_location
    when one was actually given.

    A missing or invalid start_location -- the common case today, since
    most trips are built without one -- falls back to the requested area's
    own centre, so scheduling.build_day always has real 'lat'/'lon' keys
    to work with instead of raising a KeyError over a location nobody set.
    """
    start_loc = _coerce_location(
        requirements.start_location, centre, f"{_display_area_name(requirements.area.name)} (start)")

    if _has_valid_coords(requirements.end_location):
        end_loc = dict(requirements.end_location)
        end_loc.setdefault("name", f"{_display_area_name(requirements.area.name)} (end)")
    else:
        # A trip with no end location returns to where it started. That is the
        # same PLACE but not the same label -- aliasing the dict made the
        # return card read "City of Edinburgh (start)" -- and sharing one
        # object between two roles invites a mutation through one to surprise
        # the other.
        end_loc = dict(start_loc)
        end_loc["name"] = f"{_display_area_name(requirements.area.name)} (end)"

    return start_loc, end_loc


def _resolve_day_locations(
    day_override: dict | None,
    day_index: int,
    num_days: int,
    default_start_loc: dict,
    default_final_end_loc: dict,
    centre: tuple[float, float],
    area_name: str,
) -> tuple[dict, dict]:
    """THIS day's own start/end: `day_override` (one entry of
    requirements.day_locations, already validated by requirements.py --
    see TripRequirements.day_locations in types.py) layered on top of the
    whole-trip convention `_resolve_locations` computed once for the whole
    trip.

    day_override is None (no override at all) for the ordinary case --
    every existing caller omits day_locations entirely -- in which case
    this returns exactly what `_resolve_locations`'s convention already
    dictated for this day, unchanged. When an override gives only "start"
    or only "end", the other side still falls back the same way, so a
    traveller can move a day's finish (e.g. a hotel change) without also
    having to restate where it begins.
    """
    default_end_for_day = default_final_end_loc if day_index == num_days - 1 else default_start_loc

    if not day_override:
        return default_start_loc, default_end_for_day

    start_override = day_override.get("start")
    end_override = day_override.get("end")

    start_loc = (
        _coerce_location(start_override, centre, f"{_display_area_name(area_name)} (day {day_index + 1} start)")
        if start_override is not None
        else default_start_loc
    )
    end_loc = (
        _coerce_location(end_override, centre, f"{_display_area_name(area_name)} (day {day_index + 1} end)")
        if end_override is not None
        else default_end_for_day
    )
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

    Distance comes from the travel leg's own `distance_km`, which is the
    ROAD distance travel_fn measured. It used to be re-derived here with a
    straight-line haversine, because `Leg` genuinely did not carry the figure
    -- but it has since `distance_km` was restored to show real distances on
    the travel cards, and the two disagreed by the whole road-versus-crow-flies
    ratio: a trip whose cards read 5.2 + 4.7 + 3.2 + 6.9 km summarised itself
    as "15.3 km", a total the traveller could not reach by adding up anything
    on their own screen.

    Haversine remains the fallback for a leg with no measured distance, which
    is the honest estimate when none was recorded.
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
            measured = leg.distance_km
            if isinstance(measured, (int, float)) and measured >= 0:
                distance_km += float(measured)
            elif prev is not None:
                distance_km += _haversine_km(prev[0], prev[1], leg.lat, leg.lon)
        prev = (leg.lat, leg.lon)
    return spot_count, distance_km, travel_minutes


# --------------------------------------------------------------------------
# shared helpers
# --------------------------------------------------------------------------

def _order_preserved(before_ids: list[int], after_ids: list[int]) -> bool:
    """True if `after_ids`, restricted to ids also present in `before_ids`,
    is in the same relative order as `before_ids` restricted to ids also
    present in `after_ids`.

    Used only to decide whether repair.py's own rung 1 ("move the problem
    stop to the front of the day" -- see repair.py's module docstring)
    fired under requirements.respect_order (see the RESPECT_ORDER note at
    the top of this module). Deliberately ignores MEMBERSHIP changes --
    rungs 2-4 (shorten/substitute/drop) already log their own
    human-readable line, and a drop or substitution shifting where later
    stops sit in the list is not what a traveller means by "you changed my
    order"; only an actual permutation of stops that survived is.
    """
    after_set = set(after_ids)
    before_set = set(before_ids)
    before_common = [pid for pid in before_ids if pid in after_set]
    after_common = [pid for pid in after_ids if pid in before_set]
    return before_common == after_common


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
