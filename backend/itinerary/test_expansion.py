"""Spec for itinerary/expansion.py -- how a day spends the time it has left.

A day whose window runs 09:00-18:00 was finishing at 1:06pm. The rule this
module implements, stated by the product owner:

    Available time - required activity time = surplus time.
    Distribute surplus across existing locations, breaks and flexible time.
    NEVER add another location solely to fill unused time.

So the answer to a half-empty day is a longer, richer visit to the places
already chosen -- exploring the wider site, a viewpoint, photography, a
coffee, sitting somewhere pleasant -- and an explicit block of flexible time
at the end. It is never "here is a fourth castle".

This module decides ONLY the numbers. scheduling.py still owns the clock, so
every minute this returns is applied by the one module that knows about
opening hours, travel and buffers.
"""

from itinerary.expansion import (
    ExpansionPlan,
    plan_expansion,
    reasonable_maximum_minutes,
    surplus_minutes,
)


def _spot(place_id, minutes, categories=("landmark",)):
    return {"place_id": place_id, "visit_minutes": minutes, "categories": list(categories)}


# --------------------------------------------------------------------------
# surplus -- what is actually left over
# --------------------------------------------------------------------------

def test_surplus_is_the_window_minus_everything_already_committed():
    # 09:00-18:00 is 540 minutes; 3 x 60 visiting + 60 travelling + 45 eating
    # leaves 255 unspent -- the 1:06pm finish, in one number.
    assert surplus_minutes(window_minutes=540, committed_minutes=285) == 255


def test_a_full_day_has_no_surplus_and_never_reports_a_negative_one():
    assert surplus_minutes(window_minutes=540, committed_minutes=540) == 0
    # An overrunning day is repair.py's problem, not this module's -- it must
    # not come back as "negative surplus" and start subtracting minutes.
    assert surplus_minutes(window_minutes=540, committed_minutes=600) == 0


# --------------------------------------------------------------------------
# step 1 -- longer visits, up to what is reasonable
# --------------------------------------------------------------------------

def test_a_visit_stretches_but_never_past_what_is_reasonable():
    baseline = 45
    ceiling = reasonable_maximum_minutes(baseline)
    assert ceiling > baseline, "a 45-minute stop must be able to become a longer one"
    # The stated intent: 45 minutes should be able to become 1.5-2 hours.
    assert 90 <= ceiling <= 150

    plan = plan_expansion(
        spots=[_spot(1, baseline)],
        surplus=600,  # far more than one stop could ever absorb
        include_meals=False,
    )
    assert plan.visit_minutes[1] == ceiling


def test_surplus_is_shared_across_the_stops_rather_than_dumped_on_the_first():
    plan = plan_expansion(
        spots=[_spot(1, 60), _spot(2, 60), _spot(3, 60)],
        surplus=90,
        include_meals=False,
    )
    stretched = [plan.visit_minutes[i] for i in (1, 2, 3)]
    assert all(m > 60 for m in stretched), stretched
    # evenly, give or take a rounding minute
    assert max(stretched) - min(stretched) <= 1


def test_a_day_with_no_surplus_is_left_exactly_as_it_was():
    plan = plan_expansion(
        spots=[_spot(1, 60), _spot(2, 45)],
        surplus=0,
        include_meals=True,
    )
    assert plan.visit_minutes == {1: 60, 2: 45}
    assert plan.breaks == {}
    assert plan.flex_minutes == 0
    assert plan.meal_bonus_minutes == 0


# --------------------------------------------------------------------------
# steps 2-4 -- breaks, a real meal, then flexible time
# --------------------------------------------------------------------------

def test_time_left_after_stretching_becomes_a_break_at_a_place_already_chosen():
    plan = plan_expansion(
        spots=[_spot(1, 60), _spot(2, 60)],
        surplus=600,
        include_meals=False,
    )
    assert plan.breaks, "expected a break once the visits could stretch no further"
    # attached to stops that are actually on the day -- never a new location
    assert set(plan.breaks).issubset({1, 2})


def test_a_meal_gets_longer_only_when_the_day_is_actually_eating():
    with_meal = plan_expansion(
        spots=[_spot(1, 60)], surplus=600, include_meals=True)
    without = plan_expansion(
        spots=[_spot(1, 60)], surplus=600, include_meals=False)
    assert with_meal.meal_bonus_minutes > 0
    assert without.meal_bonus_minutes == 0


def test_whatever_is_still_left_becomes_flexible_time_at_the_end():
    plan = plan_expansion(
        spots=[_spot(1, 60)], surplus=600, include_meals=False)
    assert plan.flex_minutes > 0


def test_everything_handed_out_adds_up_to_the_surplus_and_no_more():
    surplus = 300
    spots = [_spot(1, 60), _spot(2, 45), _spot(3, 30)]
    plan = plan_expansion(spots=spots, surplus=surplus, include_meals=True)

    handed_out = (
        sum(plan.visit_minutes[s["place_id"]] - s["visit_minutes"] for s in spots)
        + sum(plan.breaks.values())
        + plan.meal_bonus_minutes
        + plan.flex_minutes
    )
    assert handed_out == surplus


# --------------------------------------------------------------------------
# the rule that must never break
# --------------------------------------------------------------------------

def test_expansion_never_invents_a_place_however_much_time_is_going_spare():
    spots = [_spot(7, 60), _spot(9, 60)]
    plan = plan_expansion(spots=spots, surplus=100_000, include_meals=True)

    assert set(plan.visit_minutes) == {7, 9}
    assert set(plan.breaks).issubset({7, 9})
    assert isinstance(plan, ExpansionPlan)


def test_an_empty_day_gets_flexible_time_rather_than_a_suggestion_to_go_somewhere():
    # An area with no approved spots yet -- the live Glasgow case.
    plan = plan_expansion(spots=[], surplus=480, include_meals=False)

    assert plan.visit_minutes == {}
    assert plan.breaks == {}
    assert plan.flex_minutes == 480


def test_a_stop_is_never_stretched_past_its_own_closing_time():
    """Production, Edinburgh, 3 days, 09:00-18:00. Day 1 ended at 13:31 and
    the repair log read "shortened the visit to National Museum of Scotland
    to 20 minutes -- it would have closed before the visit was scheduled to
    end", for a visit sitting at 12:12.

    Expansion had stretched it straight through closing, validation called
    that a hard violation, and repair cut it to the bone -- leaving four and
    a half hours of the window empty, which is the exact emptiness expansion
    exists to remove.
    """
    from itinerary.expansion import plan_expansion

    spots = [
        {"place_id": 1, "visit_minutes": 60, "categories": ["Museum"],
         "max_minutes": 75},                      # closes 75 minutes after arrival
        {"place_id": 2, "visit_minutes": 60, "categories": ["Park"]},
    ]
    plan = plan_expansion(spots=spots, surplus=600, include_meals=False)

    assert plan.visit_minutes[1] <= 75, "stretched past closing time"
    # ...and the stop with no closing time on record is still free to grow,
    # so a capped neighbour does not freeze the whole day.
    assert plan.visit_minutes[2] > 60


def test_an_unknown_closing_time_never_shortens_a_visit():
    """Most GoYo places have no hours on record. A missing ceiling must mean
    "unconstrained", never "shut now" -- and expansion must never hand back a
    day shorter than the one it was given."""
    from itinerary.expansion import plan_expansion

    for ceiling in (None, {}):
        spot = {"place_id": 1, "visit_minutes": 60, "categories": ["Museum"]}
        if ceiling is not None:
            spot["max_minutes"] = None
        plan = plan_expansion(spots=[spot], surplus=120, include_meals=False)
        assert plan.visit_minutes[1] > 60

    # A ceiling already below the baseline leaves the visit alone rather than
    # shortening it: cutting a visit is repair.py's job, not expansion's.
    plan = plan_expansion(
        spots=[{"place_id": 1, "visit_minutes": 60, "categories": ["Museum"],
                "max_minutes": 10}],
        surplus=120, include_meals=False)
    assert plan.visit_minutes[1] == 60
