"""How a day spends the time it has left over.

A day whose window ran 09:00-18:00 was finishing at 1:06pm with two stops on
it. The obvious fix -- go and find more places -- is the wrong one. The rule
this module implements:

    Available time - required activity time = surplus time.
    Distribute surplus across existing locations, breaks and flexible time.
    NEVER add another location solely to fill unused time.

A half-empty day becomes a longer, richer visit to the places already chosen:
exploring the wider site, a viewpoint, photography, a coffee, sitting
somewhere pleasant, and an honest block of flexible time at the end that says
"stay longer wherever you liked most, or head back early". It never becomes a
fourth castle nobody asked for.

Surplus is spent in a deliberate order, each step taking what it reasonably
can before the next sees anything:

    1. longer visits, up to what is reasonable for that kind of place
    2. a break at a place already on the day
    3. a proper sit-down meal rather than the minimum that fits
    4. flexible time, which absorbs whatever is left

This module decides ONLY the numbers -- it is pure, takes plain dicts and
ints, and returns an ExpansionPlan. scheduling.py still owns the clock, so
every minute decided here is applied by the one module that knows about
opening hours, travel and buffers, and validation/repair still get the last
word afterwards. Like the rest of `itinerary/`, it imports no FastAPI,
SQLAlchemy or Pydantic.
"""

from __future__ import annotations

from dataclasses import dataclass, field

# --------------------------------------------------------------------------
# Tuning. These are judgement calls, not measurements -- there is no dwell
# data behind them yet (PlaceVisit will eventually supply some). The tests
# assert ORDERING and BOUNDS, never these exact numbers, so they can move
# without a test rewrite -- the same convention scoring.py's weights follow.
# --------------------------------------------------------------------------

# How much longer than its baseline a visit may reasonably run. The stated
# intent is that a 45-minute stop should be able to become 1.5-2 hours once
# you count walking the wider site, viewpoints and photographs.
_STRETCH_FACTOR = 2.5

# Nobody reasonably spends half a day at one stop, however much time is going
# spare -- past this the honest answer is flexible time, not a longer visit.
_MAX_VISIT_MINUTES = 180

# A coffee, a rest, or sitting somewhere with a view. Long enough to be worth
# putting on the plan, short enough not to swallow the afternoon.
_MAX_BREAK_MINUTES = 30

# Below this a break is not worth showing. scheduling.py guards its meals the
# same way (_MIN_MEAL_MINUTES) and for the same reason: "Break at Arthur's
# Seat - 3 min" is a plan item nobody asked for, and those minutes read
# better in the flexible block, where spare time is what they are.
_MIN_BREAK_MINUTES = 10

# How much a meal may stretch beyond scheduling.py's standard sitting, when
# the day can afford a proper one rather than the minimum that fits.
_MAX_MEAL_BONUS_MINUTES = 30


@dataclass
class ExpansionPlan:
    """What each minute of surplus was spent on. All values are ADDITIVE
    except `visit_minutes`, which is the new absolute length of each visit."""

    # place_id -> the visit's new length, baseline included
    visit_minutes: dict[int, int] = field(default_factory=dict)
    # place_id -> minutes of break to take AFTER that stop
    breaks: dict[int, int] = field(default_factory=dict)
    # extra minutes on top of the day's standard meal, 0 when not eating
    meal_bonus_minutes: int = 0
    # a closing block of unallocated time
    flex_minutes: int = 0


def surplus_minutes(window_minutes: int, committed_minutes: int) -> int:
    """What the day has left: its window minus everything already spent on
    visits, travel, buffers and meals.

    Never negative. A day that already overruns its window is repair.py's
    problem; reporting it as negative surplus here would start *subtracting*
    minutes from visits, which is the opposite of this module's job.
    """
    return max(0, window_minutes - committed_minutes)


def reasonable_maximum_minutes(baseline_minutes: int) -> int:
    """The longest a visit to this kind of place can honestly run.

    Proportional to the baseline -- a viewpoint and a national museum should
    not stretch to the same number -- but capped, because past a point the
    truthful answer is "you have spare time", not "spend five hours here".
    """
    if baseline_minutes <= 0:
        return 0
    return int(min(round(baseline_minutes * _STRETCH_FACTOR), _MAX_VISIT_MINUTES))


def plan_expansion(
    spots: list[dict],
    surplus: int,
    include_meals: bool,
) -> ExpansionPlan:
    """Decide how to spend `surplus` minutes across a day's existing stops.

    `spots` is the day's spot legs in visiting order, each
    `{"place_id", "visit_minutes", "categories"}`, and optionally
    `"max_minutes"` -- how long the stop may stay before its own closing
    time. Nothing outside that list is ever referenced: this function cannot
    add a place because it is never given one to add.
    """
    plan = ExpansionPlan(
        visit_minutes={s["place_id"]: int(s["visit_minutes"]) for s in spots},
    )
    remaining = max(0, int(surplus))
    if remaining <= 0:
        return plan

    remaining = _stretch_visits(spots, plan, remaining)
    remaining = _add_breaks(spots, plan, remaining)
    remaining = _lengthen_meal(plan, remaining, include_meals)
    plan.flex_minutes = remaining
    return plan


def _ceiling_for(spot: dict) -> int:
    """The longest this stop may become.

    Its own reasonable maximum, but never past closing time. Without the
    second half, a day with hours to spare stretched a visit straight through
    a museum's closing hour; validation then called that a hard violation and
    repair cut the visit to the bone, leaving the day finishing at 1:31pm --
    the very emptiness expansion exists to prevent. `max_minutes` absent, or
    None, means nothing is known about closing and only the baseline ceiling
    applies (unknown hours must never read as "shut" -- see validation.py).
    """
    baseline = int(spot["visit_minutes"])
    ceiling = reasonable_maximum_minutes(baseline)
    limit = spot.get("max_minutes")
    if isinstance(limit, int) and limit >= 0:
        ceiling = min(ceiling, limit)
    # Never below what the stop already had: shortening is repair.py's job,
    # and expansion must not hand back a shorter day than it was given.
    return max(ceiling, baseline)


def _stretch_visits(spots: list[dict], plan: ExpansionPlan, remaining: int) -> int:
    """Step 1 -- give the time to the places themselves, evenly.

    Evenly rather than front-loaded: a traveller reading the plan should not
    find the first stop swollen to three hours while the last keeps its
    forty-five minutes. Stops that hit their own ceiling stop taking, and
    what they would have taken is offered round again.
    """
    headroom = {
        s["place_id"]: max(0, _ceiling_for(s) - int(s["visit_minutes"]))
        for s in spots
    }
    while remaining > 0:
        takers = [pid for pid, room in headroom.items() if room > 0]
        if not takers:
            break
        # At least a minute each, so a small surplus still lands somewhere
        # instead of rounding away to nothing.
        share = max(1, remaining // len(takers))
        spent_this_round = 0
        for pid in takers:
            if remaining - spent_this_round <= 0:
                break
            give = min(share, headroom[pid], remaining - spent_this_round)
            plan.visit_minutes[pid] += give
            headroom[pid] -= give
            spent_this_round += give
        if spent_this_round == 0:
            break
        remaining -= spent_this_round
    return remaining


def _add_breaks(spots: list[dict], plan: ExpansionPlan, remaining: int) -> int:
    """Step 2 -- a coffee, a rest, or sitting somewhere with a view.

    Attached to a stop that is already on the day, never routed to a new one.
    """
    for spot in spots:
        if remaining < _MIN_BREAK_MINUTES:
            break
        minutes = min(_MAX_BREAK_MINUTES, remaining)
        plan.breaks[spot["place_id"]] = minutes
        remaining -= minutes
    return remaining


def _lengthen_meal(plan: ExpansionPlan, remaining: int, include_meals: bool) -> int:
    """Step 3 -- a proper sit-down rather than the minimum that fits."""
    if not include_meals or remaining <= 0:
        return remaining
    bonus = min(_MAX_MEAL_BONUS_MINUTES, remaining)
    plan.meal_bonus_minutes = bonus
    return remaining - bonus
