"""Turn one day's ordered stops into a real, timed-out timeline (Task C7).

routing.py decides WHICH places belong on this day and in what ORDER to
visit them. This module is the next and last step before a day is
"built": walk that order from the window's start, department by
department, and turn it into `Leg`s with real clock times -- a `stay` leg
opening the day, alternating `travel`/`spot` legs for each stop, `meal`
legs where the day's clock crosses lunch/dinner, an optional trailing
`free` leg, and a closing `stay` leg when the day is meant to end
somewhere specific.

BUFFERS ARE THE POINT of this stage, not an afterthought bolted onto
travel time. The legacy engine's gaps between "travel time" and "next
stop's actual start" were an unexplained blob of slack. Here every `spot`
leg's `buffers` dict names exactly what ate those minutes:

    traffic  -- an ESTIMATE of how much slower the trip is at this time of
                day (rush hour vs. not). GoYo has no live traffic feed, so
                this is a time-of-day HEURISTIC, not a measurement -- it
                must never be presented to a traveller as real traffic
                data. See _traffic_buffer_minutes.
    parking  -- time spent finding a spot to park, when driving.
    walk     -- parking (or drop-off point) to the actual door.
    queue    -- estimated wait to get in, scaled by popularity. The only
                popularity signal available at this stage is
                candidate.num_ratings (rating COUNT, not the star rating
                itself -- a place many people bothered to rate is a place
                many people queue for).

`travel_fn(from_lat, from_lon, to_lat, to_lon, mode) -> (distance_km,
minutes)` is INJECTED rather than called directly, and must be: real
travel time comes from OSRM, which lives in main.py, and this package may
not import main.py, FastAPI, SQLAlchemy or Pydantic (see
itinerary/types.py's module docstring). `venue_fn(lat, lon) -> list[dict]`
is likewise injected and optional -- when given, it is expected to be
shaped like osm_venues.find_food_venues()'s output, but this module does
not import osm_venues.py either; it only duck-types the dicts it's handed.

A day that cannot fit every candidate before the window closes does not
skip ahead to a later, smaller one -- `ordered` is already a route, and
skipping would break it. It stops adding stops at the first one that
doesn't fit and reports every candidate left over via `Day.warnings`, so
nothing is ever silently dropped.

Pure module: no DB session, no main.py import, no third-party imports.
Standard library plus the sibling `types` module.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field

from . import needs
from .types import Candidate, Day, Leg, TripRequirements

# --------------------------------------------------------------------------
# meal timing
# --------------------------------------------------------------------------

_LUNCH_START_MIN = 12 * 60  # 12:00 -- earliest a lunch leg is considered
_DINNER_START_MIN = 18 * 60  # 18:00 -- earliest a dinner leg is considered
_MEAL_DURATION_MINUTES = 45  # a sit-down meal break, either meal
# Below this there is no point calling it a meal; the day says so instead.
_MIN_MEAL_MINUTES = 20

# --------------------------------------------------------------------------
# buffers -- see the module docstring for what each one means
# --------------------------------------------------------------------------

# Rush-hour windows as (start, end) minute-of-day pairs. Two windows, the
# commute in and the commute home -- a plain "9-to-5" shape. This is a
# HEURISTIC, not a measurement: GoYo has no live traffic feed, so "rush
# hour costs more" is the only traffic-aware statement this module can
# honestly make, and it is labelled an estimate everywhere it surfaces.
_RUSH_HOUR_WINDOWS = ((7 * 60 + 30, 9 * 60 + 30), (16 * 60 + 30, 19 * 60))
_RUSH_HOUR_TRAFFIC_FACTOR = 0.35  # +35% of the raw travel time, estimate
_OFF_PEAK_TRAFFIC_FACTOR = 0.05  # +5% baseline slack outside rush hour

# Parking/walk are flat estimates, not distance- or time-of-day-scaled --
# there is no signal in this pipeline (no live parking-occupancy feed,
# no lot-to-door distance) that would justify pretending otherwise. Only
# `driving` needs a parking search at all; a pedestrian/transit/cyclist
# arrival still needs a short walk from wherever they were dropped to the
# actual door, just a shorter one.
_PARKING_MINUTES_DRIVING = 8
_WALK_MINUTES_DRIVING = 5
_WALK_MINUTES_OTHER = 3

# Queue time scales with candidate.num_ratings -- the only popularity
# signal this stage has (matches scoring.py's own reliance on num_ratings
# as the popularity proxy). Logarithmic, not linear: the difference
# between 10 and 100 ratings should move the queue estimate a lot more
# than the difference between 5000 and 5090 does, and a straight linear
# scale would blow past anything sane long before a place is genuinely
# "famous". Capped so one mega-popular landmark can't eat the whole day.
_QUEUE_LOG_SCALE = 3.0
_QUEUE_CAP_MINUTES = 30

# Great-circle radius for the local haversine below -- matches main.py's
# own calculate_haversine_km and the other itinerary/ modules that need
# distance (routing.py, filtering.py, scoring.py), each keeping its own
# copy rather than importing main.py or each other (see itinerary/types.py).
_EARTH_RADIUS_KM = 6371.0


def build_day(
    date: str,
    weekday: int,
    window: tuple[str, str],
    start_loc: dict,
    end_loc: dict | None,
    ordered: list[Candidate],
    requirements: TripRequirements,
    travel_fn,
    venue_fn=None,
    expansion=None,
) -> Day:
    """Build one day's timeline from an already-ordered stop list.

    `expansion` is an optional expansion.ExpansionPlan saying how to spend
    the day's leftover time -- longer visits, a break at a stop already on
    the day, a longer meal, and a closing block of flexible time. It only
    ever lengthens what is already here; it can no more add a place than
    this function can, because it names places by the ids it was handed.

    `ordered` must already be in visiting order (routing.order_route's
    job). This function only adds clock times, buffers, meals and free
    time around that order -- it never reorders or re-selects candidates.

    Candidates that would push a spot leg's departure past `window`'s end
    are left out; the walk simply stops there (see the module docstring
    for why it doesn't skip ahead) and every leftover candidate is named
    in the returned Day's `warnings` list -- the documented way this
    function reports "could not fit everything", never a raised exception
    and never a silent drop.
    """
    window_start_min = _parse_hhmm(window[0])
    window_end_min = _parse_hhmm(window[1])

    # day_index is not one of this function's parameters -- a single
    # build_day() call only ever produces ONE day's content and has no
    # idea where it sits in a multi-day trip. Whatever assembles the full
    # Plan (a later stage, not this one) is responsible for stamping the
    # real index; 0 here is a placeholder, not a claim about ordering.
    day = Day(day_index=0, date=date)

    opening_stay = Leg(
        kind="stay",
        name=start_loc.get("name") or "Start",
        lat=start_loc["lat"],
        lon=start_loc["lon"],
        arrival_hhmm=_format_hhmm(window_start_min),
        departure_hhmm=_format_hhmm(window_start_min),
        duration_minutes=0,
    )
    cursor = _Cursor(
        time_min=window_start_min,
        lat=start_loc["lat"],
        lon=start_loc["lon"],
        legs=day.legs,
    )
    cursor.legs.append(opening_stay)

    _maybe_serve_meals(cursor, requirements, window_end_min, venue_fn)

    leftover: list[Candidate] = []
    for index, candidate in enumerate(ordered):
        travel_distance_km, travel_minutes_raw, leg_mode = _timed_hop(
            cursor, candidate.lat, candidate.lon, requirements, travel_fn)
        # A hostile/buggy travel_fn returning a fraction or a negative
        # number must not corrupt the schedule -- round and floor at 0
        # rather than propagate either into every downstream leg.
        travel_minutes = max(0, round(travel_minutes_raw))

        buffers = _compute_buffers(cursor.time_min, weekday, travel_minutes, leg_mode, candidate)
        total_buffer_minutes = sum(buffers.values())

        # Every leg kind uses the same convention: arrival_hhmm is when the
        # leg BEGINS, departure_hhmm is when it ENDS, duration_minutes is
        # the gap between them. For a travel leg that means arrival_hhmm
        # is when the traveller sets off (the moment the PREVIOUS leg
        # ended) and departure_hhmm is when they reach the destination --
        # matches "arrival equals previous departure plus travel plus
        # buffers" from the spec: the spot leg right after this one adds
        # its buffers on top of THIS leg's departure_hhmm (== its own
        # arrival + duration), not the other way around.
        travel_leg_start_min = cursor.time_min
        travel_leg_end_min = travel_leg_start_min + travel_minutes
        visit_minutes = candidate.visit_minutes
        if expansion is not None:
            visit_minutes = expansion.visit_minutes.get(
                candidate.place_id, visit_minutes)
        spot_arrival_min = travel_leg_end_min + total_buffer_minutes
        spot_departure_min = spot_arrival_min + visit_minutes

        if spot_departure_min > window_end_min:
            # ordered is a ROUTE, not a bag of independent candidates --
            # stop here rather than trying the next (possibly smaller,
            # possibly closer) one out of order.
            leftover = ordered[index:]
            break

        cursor.legs.append(Leg(
            kind="travel",
            name=f"Travel to {candidate.name}",
            lat=candidate.lat,
            lon=candidate.lon,
            arrival_hhmm=_format_hhmm(travel_leg_start_min),
            departure_hhmm=_format_hhmm(travel_leg_end_min),
            duration_minutes=travel_minutes,
            distance_km=travel_distance_km,
            note=_travel_note(travel_distance_km, leg_mode, requirements),
            mode=leg_mode,
        ))
        _count_hop(cursor, travel_distance_km, leg_mode, requirements)
        cursor.legs.append(Leg(
            kind="spot",
            name=candidate.name,
            lat=candidate.lat,
            lon=candidate.lon,
            place_id=candidate.place_id,
            arrival_hhmm=_format_hhmm(spot_arrival_min),
            departure_hhmm=_format_hhmm(spot_departure_min),
            duration_minutes=visit_minutes,
            buffers=buffers,
            # GoYo's places record no access or diet facts, so a need that
            # applies to a spot is always an unconfirmed one (needs.py).
            unverified_needs=needs.spot_unverified(candidate, requirements),
        ))
        cursor.time_min = spot_departure_min
        cursor.lat, cursor.lon = candidate.lat, candidate.lon

        _maybe_add_break(cursor, expansion, candidate, window_end_min)
        _maybe_serve_meals(cursor, requirements, window_end_min, venue_fn,
                           expansion=expansion)

    # Backstop: a meal that never got a natural trigger point during the
    # walk above (touring wrapped up before its threshold, or `ordered`
    # was empty) still gets slotted in before the day ends, rather than
    # silently never happening.
    _ensure_remaining_meals(cursor, requirements, window_end_min, venue_fn,
                            expansion=expansion)

    _maybe_add_free_time(cursor, requirements, window_start_min, window_end_min,
                         expansion=expansion)

    if end_loc is not None:
        _add_closing_stay(cursor, end_loc, requirements, travel_fn)

    if leftover:
        # ONE line, in the traveller's language, with no database keys in it.
        #
        # This used to append a warning per dropped place, each naming its
        # place_id -- so a real trip screen showed three near-identical
        # sentences quoting internal ids at someone planning a holiday. The
        # places themselves are already recorded in the plan's `unscheduled`
        # list, each with its own reason; THAT is the audit trail, and this
        # is just the day saying, briefly, that it was full.
        count = len(leftover)
        day.warnings.append(
            f"{count} more nearby "
            f"{'spot' if count == 1 else 'spots'} wouldn't fit into this day."
        )

    for meal in cursor.skipped_meals:
        day.warnings.append(
            f"No room for a {meal.lower()} break on {date} before the day's "
            f"window closes at {window[1]}."
        )

    _add_needs_warnings(day, cursor)

    return day


# --------------------------------------------------------------------------
# walk state
# --------------------------------------------------------------------------

@dataclass
class _Cursor:
    """Mutable walk state threaded through build_day's loop: the day's
    current clock and position, plus which meals have already been
    served. Private to this module -- the day's actual OUTPUT is the Leg
    list it accumulates into (day.legs, handed in directly so nothing has
    to be copied back out at the end), not this bookkeeping object."""

    time_min: int
    lat: float
    lon: float
    legs: list[Leg]
    lunch_done: bool = False
    dinner_done: bool = False
    # Meals the day had no room left for. Reported in Day.warnings rather
    # than dropped quietly -- a traveller who asked for meal breaks and got
    # none deserves to be told why.
    skipped_meals: list = field(default_factory=list)
    # "No long walks" bookkeeping (needs.py): km walked so far today, and how
    # many hops were timed by transit instead because walking was too far.
    walked_km: float = 0.0
    rerouted_hops: int = 0


# --------------------------------------------------------------------------
# buffers
# --------------------------------------------------------------------------

def _compute_buffers(
    departure_min: int, weekday: int, travel_minutes: int, travel_mode: str, candidate: Candidate
) -> dict[str, int]:
    """The four named minutes that separate "travel_fn's raw estimate" from
    "actually starting the visit". See the module docstring for what each
    one means; every value here is an ESTIMATE, not a measurement."""
    return {
        "traffic": _traffic_buffer_minutes(departure_min, weekday, travel_minutes),
        "parking": _PARKING_MINUTES_DRIVING if travel_mode == "driving" else 0,
        "walk": _WALK_MINUTES_DRIVING if travel_mode == "driving" else _WALK_MINUTES_OTHER,
        "queue": _queue_buffer_minutes(candidate.num_ratings),
    }


def _traffic_buffer_minutes(departure_min: int, weekday: int, travel_minutes: int) -> int:
    # Rush hour is a weekday phenomenon in this heuristic -- a Saturday
    # 08:00 departure gets the off-peak factor, not the commute one.
    is_weekday = 0 <= weekday <= 4
    minute_of_day = departure_min % (24 * 60)
    in_rush = is_weekday and any(start <= minute_of_day < end for start, end in _RUSH_HOUR_WINDOWS)
    factor = _RUSH_HOUR_TRAFFIC_FACTOR if in_rush else _OFF_PEAK_TRAFFIC_FACTOR
    return max(0, round(travel_minutes * factor))


def _queue_buffer_minutes(num_ratings: int) -> int:
    n = max(num_ratings, 0)
    # log1p(0) == 0, so an unrated place gets no queue estimate at all --
    # "no signal" reads as "no known queue", not a made-up wait.
    minutes = math.log1p(n) * _QUEUE_LOG_SCALE
    return int(min(_QUEUE_CAP_MINUTES, round(minutes)))


# --------------------------------------------------------------------------
# meals
# --------------------------------------------------------------------------

def _maybe_serve_meals(cursor: _Cursor, requirements: TripRequirements, window_end_min: int, venue_fn, expansion=None) -> None:
    """Opportunistic check, called at every point in the walk where the
    traveller's clock/position is known: insert a meal the moment the
    day's clock naturally crosses that meal's sensible start time, using
    wherever the traveller actually is right then -- not the day's last
    stop, which is what a single end-of-day check would use instead."""
    if not requirements.include_meals:
        return

    if not cursor.lunch_done and cursor.time_min >= _LUNCH_START_MIN and cursor.time_min < window_end_min:
        if not _insert_meal(cursor, "Lunch", venue_fn, window_end_min, expansion, requirements):
            cursor.skipped_meals.append("Lunch")
        cursor.lunch_done = True

    # "if the window reaches the evening" -- a day that closes at or
    # before 18:00 never gets a dinner leg at all, regardless of the walk.
    reaches_evening = window_end_min > _DINNER_START_MIN
    if (
        reaches_evening
        and not cursor.dinner_done
        and cursor.time_min >= _DINNER_START_MIN
        and cursor.time_min < window_end_min
    ):
        if not _insert_meal(cursor, "Dinner", venue_fn, window_end_min, expansion, requirements):
            cursor.skipped_meals.append("Dinner")
        cursor.dinner_done = True


def _ensure_remaining_meals(cursor: _Cursor, requirements: TripRequirements, window_end_min: int, venue_fn, expansion=None) -> None:
    """Backstop for a meal whose sensible window the walk never actually
    passed through -- e.g. touring wrapped up at 17:00 on a day that runs
    to 21:00 (dinner's 18:00 threshold was never reached mid-walk), or
    `ordered` was empty and the opportunistic check above only ever ran
    once, at the day's start. Forwards the clock to the meal's sensible
    start time when there is still room for it, rather than leaving it
    out."""
    if not requirements.include_meals:
        return

    if not cursor.lunch_done and window_end_min > _LUNCH_START_MIN:
        _absorb_wait_into_previous_leg(cursor, _LUNCH_START_MIN)
        cursor.time_min = max(cursor.time_min, _LUNCH_START_MIN)
        if cursor.time_min < window_end_min:
            if not _insert_meal(cursor, "Lunch", venue_fn, window_end_min, expansion, requirements):
                cursor.skipped_meals.append("Lunch")
            cursor.lunch_done = True

    if not cursor.dinner_done and window_end_min > _DINNER_START_MIN:
        _absorb_wait_into_previous_leg(cursor, _DINNER_START_MIN)
        cursor.time_min = max(cursor.time_min, _DINNER_START_MIN)
        if cursor.time_min < window_end_min:
            if not _insert_meal(cursor, "Dinner", venue_fn, window_end_min, expansion, requirements):
                cursor.skipped_meals.append("Dinner")
            cursor.dinner_done = True


def _absorb_wait_into_previous_leg(cursor: _Cursor, target_min: int) -> None:
    """Stretch the last stop so it runs up to `target_min`, instead of
    leaving the plan silent.

    A meal has an earliest sensible hour, so a day whose stops finish before
    it used to jump the clock forward -- and the plan simply stopped saying
    what was happening in between. On a live trip that was a blank stretch
    from 11:12 to noon: the traveller IS somewhere during those minutes, at
    the place they just visited, and a plan that goes quiet reads as a bug
    rather than as free time.

    Only a stop can absorb it. Lengthening a travel leg would claim the
    journey took longer than it does, and lengthening the base bookend would
    say they went home and came back.
    """
    wait = target_min - cursor.time_min
    if wait <= 0 or not cursor.legs:
        return

    last = cursor.legs[-1]
    if last.kind in ("spot", "break"):
        last.departure_hhmm = _format_hhmm(target_min)
        last.duration_minutes += wait
        cursor.time_min = target_min
        return

    # Nothing to linger at -- a day in an area with no approved spots yet has
    # only its base bookend, and stretching THAT would say the traveller went
    # home and came back. Unclaimed time is free time, and offering it is
    # better than three hours of silence before lunch, which is what a live
    # Glasgow plan showed.
    cursor.legs.append(Leg(
        kind="free",
        name="Free time",
        lat=cursor.lat,
        lon=cursor.lon,
        arrival_hhmm=_format_hhmm(cursor.time_min),
        departure_hhmm=_format_hhmm(target_min),
        duration_minutes=wait,
    ))
    cursor.time_min = target_min


def _insert_meal(cursor: _Cursor, label: str, venue_fn, window_end_min: int, expansion=None,
                 requirements: TripRequirements | None = None) -> bool:
    """Serve a meal at the cursor, or report that it would not fit.

    A meal used to be committed as a fixed block the moment its START fell
    inside the window, so a day ending at 18:10 got a dinner running to
    18:45. Nothing downstream could clean that up: meal legs carry no
    place_id, so repair.py skips them, and the day shipped with a hard
    violation and an empty repair log. A short meal is worth having; one
    that runs past the end of the traveller's day is not.
    """
    available = window_end_min - cursor.time_min
    if available < _MIN_MEAL_MINUTES:
        return False
    # A day with time going spare can afford a proper sit-down rather than
    # the standard block (expansion.py's step 3) -- still never longer than
    # what is actually left in the window.
    bonus = getattr(expansion, "meal_bonus_minutes", 0) if expansion else 0
    minutes = min(_MEAL_DURATION_MINUTES + max(0, bonus), available)

    wanted = needs.meal_needs(requirements) if requirements is not None else []
    # A meal leg has no travel leg of its own, so on a walking trip with "no
    # long walks" the walk to the venue is held to what is left of the day's
    # walking here -- measured in a straight line, the only distance known.
    max_km = None
    if requirements is not None and needs.limits_walking(requirements):
        max_km = min(needs.MAX_WALK_LEG_KM, needs.MAX_WALK_DAY_KM - cursor.walked_km)
    venue, ruled_out = _nearest_named_venue(cursor.lat, cursor.lon, venue_fn, wanted, max_km)
    verified: list[str] = []
    unverified: list[str] = []
    if venue is not None:
        name = venue["name"]
        lat, lon = venue["lat"], venue["lon"]
        if requirements is not None and requirements.travel_mode == "walking":
            cursor.walked_km += _haversine_km(cursor.lat, cursor.lon, lat, lon)
        note = "nearest OSM food venue to the traveller at this hour"
        if wanted:
            # Only what the venue's own tags confirm is claimed; everything
            # else the traveller asked for is said to be unconfirmed.
            verified = [n for n in wanted if needs.venue_verdict(venue, n) == "yes"]
            unverified = [n for n in wanted if n not in verified]
            note = "nearby place to eat"
            if verified:
                note += f" listed as {', '.join(verified)} on OpenStreetMap"
            if unverified:
                note += f"; not confirmed: {', '.join(unverified)} -- check before you go"
    elif ruled_out:
        # Every nearby venue is tagged as NOT suiting the traveller, or is
        # past their walking limit, so none is named -- a plain break where
        # they are, and they choose for themselves.
        name = f"{label} break"
        lat, lon = cursor.lat, cursor.lon
        note = ("meal break -- no place to eat nearby is listed as suitable "
                "for your needs on OpenStreetMap"
                if ruled_out == "refused" else
                "meal break -- no place to eat is within your walking limit from here")
    else:
        # venue_fn is None, returned nothing usable, or raised -- either
        # way this leg must still exist. A meal break with no discoverable
        # venue still happens at wherever the traveller currently is.
        name = f"{label} break"
        lat, lon = cursor.lat, cursor.lon
        note = "generic meal break -- no nearby venue data available"

    arrival_min = cursor.time_min
    departure_min = arrival_min + minutes
    cursor.legs.append(Leg(
        kind="meal",
        name=name,
        lat=lat,
        lon=lon,
        arrival_hhmm=_format_hhmm(arrival_min),
        departure_hhmm=_format_hhmm(departure_min),
        duration_minutes=minutes,
        note=note,
        verified_needs=verified,
        unverified_needs=unverified,
    ))
    cursor.time_min = departure_min
    cursor.lat, cursor.lon = lat, lon
    return True


def _nearest_named_venue(lat: float, lon: float, venue_fn, wanted=(),
                         max_km: float | None = None) -> tuple[dict | None, str]:
    """The best named venue_fn() result near (lat, lon), and -- when there is
    none -- why every named venue was ruled out: "refused" by `wanted` (the
    traveller's needs) or "too_far" past `max_km` (their walking limit).

    With no needs this is simply the closest one. With needs, a venue whose
    OSM tags say "no" to any of them is never chosen, and the rest are ranked
    by how many needs they CONFIRM, then by distance -- so a vegan traveller
    walks a little further to the place tagged vegan rather than being sent
    to the nearest grill.

    (None, "") for any failure at all -- venue_fn is None, returns [],
    returns venues with no usable name, or raises. Matches
    osm_venues.find_food_venues()'s own "never fail the caller" contract: a
    flaky lookup degrades to a generic meal leg instead of breaking the
    whole day's build."""
    if venue_fn is None:
        return None, ""
    try:
        venues = venue_fn(lat, lon)
    except Exception:
        return None, ""
    if not venues:
        return None, ""
    named = [v for v in venues if v.get("name")]
    if not named:
        return None, ""
    wanted = list(wanted)
    allowed = [v for v in named if not needs.refuses_any(v, wanted)]
    if not allowed:
        return None, "refused"
    if max_km is not None:
        allowed = [v for v in allowed if _haversine_km(lat, lon, v["lat"], v["lon"]) <= max_km]
        if not allowed:
            return None, "too_far"
    return min(allowed, key=lambda v: (
        -needs.confirmed_count(v, wanted),
        _haversine_km(lat, lon, v["lat"], v["lon"]),
    )), ""


# --------------------------------------------------------------------------
# breaks
# --------------------------------------------------------------------------

def _maybe_add_break(cursor: _Cursor, expansion, candidate, window_end_min: int) -> None:
    """A coffee, a rest, or sitting somewhere with a view, taken AT the stop
    just visited -- expansion.py's answer to a day with time going spare.

    It borrows the stop's own coordinates rather than looking anywhere up:
    a break is time spent where the traveller already is, never a detour to
    somewhere new.
    """
    if expansion is None:
        return
    minutes = expansion.breaks.get(candidate.place_id, 0)
    if minutes <= 0:
        return
    # Never run the day past its own end for a break -- unlike getting home,
    # a rest is exactly the kind of thing that gives way.
    minutes = min(minutes, window_end_min - cursor.time_min)
    if minutes <= 0:
        return

    arrival_min = cursor.time_min
    departure_min = arrival_min + minutes
    cursor.legs.append(Leg(
        kind="break",
        name=f"Break at {candidate.name}",
        lat=candidate.lat,
        lon=candidate.lon,
        arrival_hhmm=_format_hhmm(arrival_min),
        departure_hhmm=_format_hhmm(departure_min),
        duration_minutes=minutes,
    ))
    cursor.time_min = departure_min


# --------------------------------------------------------------------------
# free time
# --------------------------------------------------------------------------

def _maybe_add_free_time(cursor: _Cursor, requirements: TripRequirements, window_start_min: int, window_end_min: int, expansion=None) -> None:
    """A single trailing 'free' leg reserving free_time_ratio of the whole
    window -- reserved, not packed to the last minute, and always at the
    END rather than scattered through the day.

    When an expansion plan is in force its flex block wins: that figure is
    whatever was left after longer visits, breaks and a proper meal had
    taken what they reasonably could, which is a better answer than a flat
    ratio of the window."""
    flex_minutes = getattr(expansion, "flex_minutes", 0) if expansion else 0
    if requirements.free_time_ratio <= 0 and flex_minutes <= 0:
        return

    window_span_min = window_end_min - window_start_min
    free_minutes = max(
        flex_minutes,
        int(round(window_span_min * requirements.free_time_ratio)),
    )
    # Never claim more than what's actually left in the window -- a day
    # already full of stops/meals shrinks (or drops) the free block rather
    # than running the day past its own end.
    free_minutes = max(0, min(free_minutes, window_end_min - cursor.time_min))
    if free_minutes <= 0:
        return

    arrival_min = cursor.time_min
    departure_min = arrival_min + free_minutes
    cursor.legs.append(Leg(
        kind="free",
        name="Free time",
        lat=cursor.lat,
        lon=cursor.lon,
        arrival_hhmm=_format_hhmm(arrival_min),
        departure_hhmm=_format_hhmm(departure_min),
        duration_minutes=free_minutes,
    ))
    cursor.time_min = departure_min


# --------------------------------------------------------------------------
# closing leg
# --------------------------------------------------------------------------

def _add_closing_stay(cursor: _Cursor, end_loc: dict, requirements: TripRequirements, travel_fn) -> None:
    """Travel to end_loc, then a zero-duration closing 'stay' leg there --
    the day always makes it "home", even if that pushes past the window
    (getting back to lodging is not optional the way an extra sightseeing
    stop is)."""
    travel_distance_km, travel_minutes_raw, leg_mode = _timed_hop(
        cursor, end_loc["lat"], end_loc["lon"], requirements, travel_fn)
    travel_minutes = max(0, round(travel_minutes_raw))

    # Same arrival=leg-start / departure=leg-end convention as every other
    # leg (see the matching comment in build_day's main loop).
    travel_leg_start_min = cursor.time_min
    travel_leg_end_min = travel_leg_start_min + travel_minutes
    cursor.legs.append(Leg(
        kind="travel",
        name=f"Travel to {end_loc.get('name') or 'destination'}",
        lat=end_loc["lat"],
        lon=end_loc["lon"],
        arrival_hhmm=_format_hhmm(travel_leg_start_min),
        departure_hhmm=_format_hhmm(travel_leg_end_min),
        duration_minutes=travel_minutes,
        distance_km=travel_distance_km,
        note=_travel_note(travel_distance_km, leg_mode, requirements),
        mode=leg_mode,
    ))
    _count_hop(cursor, travel_distance_km, leg_mode, requirements)
    cursor.legs.append(Leg(
        kind="stay",
        name=end_loc.get("name") or "End",
        lat=end_loc["lat"],
        lon=end_loc["lon"],
        arrival_hhmm=_format_hhmm(travel_leg_end_min),
        departure_hhmm=_format_hhmm(travel_leg_end_min),
        duration_minutes=0,
    ))
    cursor.time_min = travel_leg_end_min


# --------------------------------------------------------------------------
# travel needs -- see needs.py for what each one can be checked against
# --------------------------------------------------------------------------

def _timed_hop(cursor: _Cursor, to_lat: float, to_lon: float,
               requirements: TripRequirements, travel_fn) -> tuple:
    """(distance_km, minutes, mode) for the hop from the cursor.

    On a walking trip with "no long walks", a hop that is too long to walk --
    on its own, or on top of what the day has walked already -- is timed by
    transit instead. The stop is kept: the traveller chose it, and losing it
    would be the bigger surprise. Nothing is counted here; the hop may still
    not fit the day (see _count_hop)."""
    mode = requirements.travel_mode
    if needs.limits_walking(requirements):
        # A walk is never shorter than the straight line, so a hop already
        # over the limit as the crow flies need not ask for a walking route
        # only to throw it away.
        crow_km = _haversine_km(cursor.lat, cursor.lon, to_lat, to_lon)
        if needs.too_far_to_walk(crow_km, cursor.walked_km):
            mode = needs.WALK_FALLBACK_MODE
            distance_km, minutes = travel_fn(cursor.lat, cursor.lon, to_lat, to_lon, mode)
            return distance_km, minutes, mode
    distance_km, minutes = travel_fn(cursor.lat, cursor.lon, to_lat, to_lon, mode)
    if needs.limits_walking(requirements) and needs.too_far_to_walk(distance_km, cursor.walked_km):
        mode = needs.WALK_FALLBACK_MODE
        distance_km, minutes = travel_fn(cursor.lat, cursor.lon, to_lat, to_lon, mode)
    return distance_km, minutes, mode


def _count_hop(cursor: _Cursor, distance_km: float, mode: str,
               requirements: TripRequirements) -> None:
    """Book a hop that made it into the day: walked distance towards the
    day's cap, or one more hop switched away from walking."""
    if mode == "walking":
        if math.isfinite(distance_km):
            cursor.walked_km += max(0.0, distance_km)
    elif mode != requirements.travel_mode:
        cursor.rerouted_hops += 1


def _travel_note(distance_km: float, mode: str, requirements: TripRequirements) -> str:
    note = f"{distance_km:.1f} km by {mode} (estimate)"
    if mode != requirements.travel_mode:
        note += " -- over your walking limit, so timed by public transport"
    return note


def _add_needs_warnings(day: Day, cursor: _Cursor) -> None:
    """Say, in the day's own notes, what the traveller's needs changed and
    which named places could not be confirmed for them. Day.warnings is
    what every app build already shows, so this reaches travellers before
    any app update does."""
    if cursor.rerouted_hops:
        count = cursor.rerouted_hops
        # Either cap can be the reason -- a long hop, or a short one after the
        # day has already walked its limit -- so the line names both.
        day.warnings.append(
            f"{count} {'hop is' if count == 1 else 'hops are'} timed by public transport "
            f"instead, to keep each walk to {needs.MAX_WALK_LEG_KM:g} km and the day's "
            f"walking to {needs.MAX_WALK_DAY_KM:g} km -- GoYo can't confirm a bus or tram "
            "runs there."
        )

    unconfirmed: list[str] = []
    names: list[str] = []
    for leg in day.legs:
        if leg.kind != "meal" or not leg.unverified_needs:
            continue
        for need in leg.unverified_needs:
            if need not in unconfirmed:
                unconfirmed.append(need)
        if leg.name not in names:
            names.append(leg.name)
    if names:
        day.warnings.append(
            f"Not confirmed for {', '.join(unconfirmed)}: {', '.join(names)}. "
            "Check before you go."
        )


# --------------------------------------------------------------------------
# time helpers
# --------------------------------------------------------------------------

def _parse_hhmm(value: str) -> int:
    """"HH:MM" -> minute-of-day. Unlike hours.py's _parse_hhmm this does
    not need to tolerate garbage input -- window bounds and location dicts
    come from requirements.py/routing.py, already-validated internal
    callers, not raw user input, so a malformed value is a real bug that
    should raise rather than be silently swallowed here."""
    hour_str, minute_str = value.split(":")
    return int(hour_str) * 60 + int(minute_str)


def _format_hhmm(minute_of_day: int) -> str:
    """minute-of-day -> "HH:MM". Deliberately does NOT wrap at 24:00 the
    way a real clock would -- a day that overruns past midnight (the
    closing leg is allowed to, on purpose; see _add_closing_stay) must
    keep counting forward (e.g. "24:15") so every later monotonic-time
    comparison in this module and in tests stays simple minute arithmetic,
    matching hours.py's own preference for raw minute math over wrapped
    clock time."""
    hour, minute = divmod(minute_of_day, 60)
    return f"{hour:02d}:{minute:02d}"


def _haversine_km(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    dlat = math.radians(lat2 - lat1)
    dlon = math.radians(lon2 - lon1)
    a = (
        math.sin(dlat / 2) ** 2
        + math.cos(math.radians(lat1)) * math.cos(math.radians(lat2)) * math.sin(dlon / 2) ** 2
    )
    c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a))
    return _EARTH_RADIUS_KM * c
