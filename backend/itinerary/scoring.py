"""How good is this place, for THIS traveller, on THIS day (Task C5, GREEN).

This is the heart of the rebuild. The legacy engine in main.py ranked
candidates by star rating and a boolean "does one interest match" check --
"what is popular". This module asks a narrower, harder question instead:
given one specific traveller's stated interests/budget/must-sees, one
specific day's touring window and weather, and where the day already
starts, how good a fit is THIS candidate, right now, compared to the
others competing for the same slot?

`score()` is a pure function: it reads a Candidate, a TripRequirements and
a ScoreContext and returns a ScoredCandidate (candidate + a 0..1 score +
short human-readable reasons). It has no opinion about ORDER -- routing.py
and scheduling.py decide which day and slot a candidate is even being
considered for; this module only judges the one candidate it's handed
against the one context it's given. Calling it once per (candidate, day)
pair as the day is built up is what lets `context.chosen` do its job (see
the uniqueness factor below).

Like the rest of `itinerary/`, this module takes the types defined in
itinerary/types.py and returns them unchanged; it does not import main.py,
FastAPI, SQLAlchemy or Pydantic (see itinerary/types.py's module
docstring). `candidate.hours` is duck-typed as an `hours.WeeklyHours`
(open_minutes_in_window) rather than imported, matching filtering.py's
approach, so this module has no compile-time dependency on hours.py.

The tests in test_scoring.py assert ORDERING PROPERTIES only ("interest
match beats no match, all else equal"; "must-see always wins an otherwise
tied comparison"), never exact floats -- the weights below are tuned by
feel and will keep moving as the product does, and a float-pinned test
would break on every tweak while proving nothing about whether the
ranking is actually right.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field

from .types import Candidate, ScoredCandidate, TripRequirements

# --------------------------------------------------------------------------
# Weights -- the ONE place that decides how much each factor moves the
# final score. Tune here; nothing else in this module, and none of the
# ordering tests in test_scoring.py, should ever need to change when these
# numbers do.
#
#   must_see  is the single biggest weight on purpose. A traveller who
#             explicitly pinned a place must see it rank above an
#             otherwise-identical non-must-see -- and because it is the
#             only factor that can independently swing the total by this
#             much, that holds regardless of how the other weights below
#             get retuned later.
#   interest  and quality come next, because "best for THIS traveller" is
#             mostly about what they said they want and how good the place
#             actually is -- these two ARE the headline signal, everything
#             else is a tie-breaker around them.
#   hours_fit and weather matter but are secondary: a place that's only
#             open for ten minutes of the window or is a washout in the
#             forecast should lose to a similar place without that
#             problem, but neither should override "this is exactly what
#             they asked for".
#   cost_fit, proximity and uniqueness are the smallest weights -- real
#             tie-breakers (does the price suit the budget, is it a short
#             hop from here, does it avoid making the day four museums in
#             a row) that should decide between close calls, not overturn
#             a clearly better match.
#
# Weights sum to 1.0, so a weighted sum of factors that are each already
# 0..1 is itself always 0..1 (a convex combination can't leave the range
# its inputs are in). outside_area is deliberately NOT one of these: it is
# a flat deduction for a specific circumstance (see _OUTSIDE_AREA_PENALTY),
# not a normal preference to be traded off against the others.
# --------------------------------------------------------------------------
_WEIGHTS = {
    "must_see": 0.22,
    "interest": 0.14,
    # What the traveller has actually been SAVING, as opposed to what they
    # ticked. Weighted below stated interests on purpose: this one is inferred,
    # and an inference should not outrank a statement.
    "preference_fit": 0.12,
    "quality": 0.13,
    "hours_fit": 0.11,
    "weather": 0.09,
    "cost_fit": 0.07,
    "proximity": 0.08,
    "uniqueness": 0.04,
}
assert abs(sum(_WEIGHTS.values()) - 1.0) < 1e-9, "scoring weights must sum to 1.0"

# Quick build ("one tap") has no interests and no must-sees to work with, so
# `interest` and `must_see` -- 43% of the weight between them -- contribute
# the same flat amount to every candidate and decide nothing. What is left
# ranks chiefly on the star rating, which is "what is popular", not "what is
# worth this traveller's day".
#
# So in quick mode that freed weight goes to PROMINENCE: how established and
# distinctive a place is. Deliberately a different question from quality --
# quality asks how good the average is, prominence asks how much standing is
# behind it. A landmark eight hundred people rated at 4.4 should beat a place
# with a perfect five from three.
_QUICK_WEIGHTS = {
    "must_see": 0.04,      # still honoured when a quick build does pin one
    "interest": 0.04,      # ditto for a saved travel preference
    "prominence": 0.22,
    # The heaviest here of anywhere: quick build is the mode where the
    # traveller has said nothing at all, so what they have been saving is the
    # only thing that makes the trip theirs rather than generically good.
    "preference_fit": 0.15,
    "quality": 0.13,
    "hours_fit": 0.11,
    "weather": 0.09,
    "cost_fit": 0.07,
    "proximity": 0.11,
    "uniqueness": 0.04,
}
assert abs(sum(_QUICK_WEIGHTS.values()) - 1.0) < 1e-9, "quick weights must sum to 1.0"

# Ratings needed before a place counts as fully established. Not a threshold
# -- the curve is smooth (see _prominence_factor) -- just the scale on which
# "a lot of people have been here" saturates.
_PROMINENCE_SATURATION_RATINGS = 200


def _weights_for(requirements: TripRequirements) -> dict[str, float]:
    return _QUICK_WEIGHTS if requirements.mode == "quick" else _WEIGHTS

# Flat deduction applied AFTER the weighted sum when a must-see was pinned
# outside the chosen area. "Mild" per the spec: it must not be able to sink
# a must-see below a mediocre in-area place on its own (0.15 is smaller
# than the must_see weight itself), it just discourages the detour when a
# comparable in-area alternative exists.
_OUTSIDE_AREA_PENALTY = 0.15

# Flat deduction, proportional to how much of a candidate's character a day
# already has, applied AFTER the weighted sum.
#
# The `uniqueness` weight below was supposed to cover this on its own and
# could not: at 0.04 a perfect duplicate lost four percent of its score,
# which any real difference in rating or prominence swamped. Live plans came
# back with two "Mountain peak"s on one day, and two "Photo spot"s on
# another. Variety is not a tie-breaker -- a day of two of the same thing is
# a worse day than one of each, even when the duplicate is the better place.
#
# Proportional, so a place that is BOTH a photo spot and a museum still
# brings something a photo-spot day does not have. And a deduction rather
# than a veto: an area of nothing but mountain peaks must still produce a
# trip, so this reorders candidates, it never disqualifies them.
_REPEAT_CATEGORY_PENALTY = 0.20

# Bayesian ("IMDB-style") shrinkage constants for the quality factor -- see
# _quality_factor for the full explanation of why this stops a 5.0 from
# two people beating a 4.6 from four hundred.
_QUALITY_PRIOR_RATING = 3.5  # neutral midpoint assumed before any real votes are seen
_QUALITY_PRIOR_WEIGHT = 10   # the prior's "worth", in equivalent vote count
_QUALITY_MAX_RATING = 5.0

# Distance, in km, at which the proximity factor crosses ~0.5. Smooth decay
# rather than a hard cutoff -- see _proximity_factor.
_PROXIMITY_HALF_SCORE_KM = 5.0

# Great-circle radius for the local haversine below. Matches main.py's own
# `calculate_haversine_km` and filtering.py's private copy, but implemented
# locally -- itinerary/ may not import main.py (see itinerary/types.py),
# and this module does not import filtering.py either, so each stage stays
# independently testable.
_EARTH_RADIUS_KM = 6371.0


@dataclass
class ScoreContext:
    """Everything about the day being filled that isn't on the candidate
    or the trip's overall requirements -- the "when/where/what's already
    decided" half of the scoring question."""

    date: str                          # ISO date of the day being filled
    weekday: int                       # 0=Monday .. 6=Sunday
    window: tuple[str, str]            # that day's touring window, "HH:MM"
    origin: tuple[float, float]        # where the day starts (lat, lon)
    chosen: list[Candidate] = field(default_factory=list)  # already picked for this day


def score(candidate: Candidate, requirements: TripRequirements, context: ScoreContext) -> ScoredCandidate:
    """Score one candidate for one day. Pure: no I/O, no mutation, same
    inputs always produce the same output."""
    reasons: list[str] = []
    total = 0.0
    weights = _weights_for(requirements)

    for weight_key, factor_fn in (
        ("must_see", lambda: _must_see_factor(candidate, requirements)),
        ("interest", lambda: _interest_factor(candidate, requirements)),
        ("prominence", lambda: _prominence_factor(candidate)),
        ("preference_fit", lambda: _preference_fit_factor(candidate, requirements)),
        ("quality", lambda: _quality_factor(candidate)),
        ("hours_fit", lambda: _hours_fit_factor(candidate, context)),
        ("weather", lambda: _weather_factor(candidate, context)),
        ("cost_fit", lambda: _cost_fit_factor(candidate, requirements)),
        ("uniqueness", lambda: _uniqueness_factor(candidate, context, requirements)),
    ):
        weight = weights.get(weight_key, 0.0)
        if weight <= 0.0:
            continue  # not a factor in this mode -- don't pay for it, don't explain it
        factor, reason = factor_fn()
        total += weight * factor
        if reason:
            reasons.append(reason)

    # Proximity needs the distance for its own reason text AND for the
    # outside_area reason below, so it's computed once here rather than
    # folded into the loop above.
    distance_km = _haversine_km(context.origin[0], context.origin[1], candidate.lat, candidate.lon)
    factor, reason = _proximity_factor(distance_km)
    total += weights["proximity"] * factor
    if reason:
        reasons.append(reason)

    # ...but never against a place the traveller actually asked for. Variety
    # is a tie-breaker among the places WE chose, never a reason to discard a
    # request. In quick mode the must_see weight is 0.04 and this penalty is
    # 0.20, so without this exemption a second same-category must-see was
    # outranked five to one: three saved "Photo spot" places produced a trip
    # with one of them on it and a tourist attraction nobody asked for in
    # their place.
    if not _asked_for(candidate, requirements):
        repeat = _repeat_fraction(candidate, context)
        if repeat > 0:
            total -= _REPEAT_CATEGORY_PENALTY * repeat

    if candidate.outside_area:
        # A must-see pinned beyond the chosen area gets its place -- see
        # types.py's outside_area docstring -- but the detour is real, so
        # it costs a fixed amount and says why, rather than silently
        # ranking as if the trip centre didn't matter.
        total -= _OUTSIDE_AREA_PENALTY
        reasons.append(f"{distance_km:.1f} km detour outside the chosen area")

    total = max(0.0, min(1.0, total))
    return ScoredCandidate(candidate=candidate, score=total, reasons=reasons)


# --------------------------------------------------------------------------
# must-see
# --------------------------------------------------------------------------

def _asked_for(candidate: Candidate, requirements: TripRequirements) -> bool:
    """Did the traveller name this place themselves?

    Both of the variety mechanisms below consult this. Variety is a
    tie-breaker among the places the ENGINE chose; penalising a place someone
    explicitly asked for, because it resembles another place they explicitly
    asked for, is the engine second-guessing the request. Three saved "Photo
    spot" places produced a trip with one of them on it.
    """
    return candidate.place_id in requirements.must_see_ids


def _must_see_factor(candidate: Candidate, requirements: TripRequirements) -> tuple[float, str | None]:
    if candidate.place_id in requirements.must_see_ids:
        return 1.0, "a must-see you asked for"
    return 0.0, None


# --------------------------------------------------------------------------
# interest match
# --------------------------------------------------------------------------

def _interest_factor(candidate: Candidate, requirements: TripRequirements) -> tuple[float, str | None]:
    interests = set(requirements.interests)
    if not interests:
        return 0.5, None  # nothing stated -- no opinion either way, not a penalty

    matched = set(candidate.category_names) & interests
    if not matched:
        return 0.0, None

    # Fraction of the traveller's stated interests this one candidate
    # covers -- capped at 1.0 so a candidate covering every interest never
    # outweighs the rest of the score just for having a long category list.
    fraction = min(len(matched) / len(interests), 1.0)
    names = ", ".join(sorted(matched))
    return fraction, f"matches your interest in {names}"


# --------------------------------------------------------------------------
# quality
# --------------------------------------------------------------------------

def _preference_fit_factor(candidate: Candidate, requirements: TripRequirements) -> tuple[float, str | None]:
    """How well this place matches what the traveller has actually been saving.

    The profile is learned rather than stated (backend/preferences.py), so it
    is read against the candidate's categories and averaged: a place in two
    categories, one loved and one indifferent, lands between them rather than
    inheriting the best of the two.

    NEUTRAL is the answer for anything unknown -- a traveller with no history,
    a place in no category, a category never seen before. That matters more
    than it sounds: an empty profile must rank exactly as it did before any of
    this existed, or every new traveller would quietly get a worse trip than
    they used to.
    """
    scores = requirements.preference_scores
    if not scores or not candidate.category_names:
        return 0.5, None

    known = [scores[name] for name in candidate.category_names if name in scores]
    if not known:
        return 0.5, None

    factor = max(0.0, min(1.0, sum(known) / len(known)))
    reason = None
    if factor >= 0.7:
        reason = "the kind of place you keep saving"
    elif factor <= 0.3:
        # Said plainly rather than hidden: it is still in the running, it just
        # is not what this traveller tends to go for.
        reason = "less like your usual trips"
    return factor, reason


# Where a place with nothing measured about it sits. Neutral, deliberately:
# an unrated place may simply be new to GoYo.
_UNRATED_PROMINENCE = 0.4


def _online_blend_weight() -> tuple[float, float]:
    """The configured GoYo/online split, or the default if knowledge/ is not
    importable -- itinerary/ must not depend on it."""
    try:
        from knowledge.scoring import blend_weights
        return blend_weights()
    except Exception:
        return 0.70, 0.30


def _prominence_factor(candidate: Candidate) -> tuple[float, str | None]:
    """How established a place is -- the standing behind it, not its average.

    Quality already asks "how good is it", and Bayesian shrinkage already
    stops a thinly-rated 5.0 from winning on average alone. This asks the
    separate question a traveller with no stated interests actually needs
    answered: of the places I could see today, which are the ones that
    matter here?

    Rating VOLUME is the only proxy GoYo has for that today -- there is no
    popularity index behind the places table -- so this is deliberately a
    smooth saturating curve over the vote count rather than a pretend
    authority score. It flattens out once a place is clearly well known, so
    eight hundred ratings and two thousand rank alike; the difference
    between three and three hundred is what it is really measuring.
    """
    # A real measurement beats a proxy. popularity is computed from saves,
    # completed visits AND ratings, relative to the place's own area, so it
    # answers this question directly instead of inferring it from vote count.
    if candidate.popularity is not None:
        factor = max(0.0, min(1.0, candidate.popularity))
        return factor, ("one of the area's best-known spots" if factor >= 0.66 else None)

    n = max(candidate.num_ratings or 0, 0)
    if n <= 0:
        # Nothing GoYo has measured. If the open data knows the place, use
        # that -- a place discovered from Wikidata has no saves, no visits and
        # no ratings by definition, so without this it can never be chosen at
        # all and merely distorts the day clustering it takes part in.
        #
        # Strictly BELOW a real measurement: this only ever answers when GoYo
        # has nothing of its own to say.
        if candidate.online_importance is not None:
            # Anchored at the neutral default and moved by the CONFIGURED
            # online weight, not taken at face value. Used raw, a
            # well-documented castle scored 0.9 against the 0.4 a GoYo place
            # with no popularity measurement gets, so discovered places
            # outranked curated ones wholesale: a three-day Edinburgh trip
            # came back as Deep Sea World, Roslin and Bonnyrigg, 146 km of
            # driving, with Edinburgh Castle and Holyrood nowhere on it.
            #
            # GoYo's own data stays authoritative, which is the requirement.
            _, online_weight = _online_blend_weight()
            factor = _UNRATED_PROMINENCE + (
                max(0.0, min(1.0, candidate.online_importance))
                - _UNRATED_PROMINENCE) * online_weight
            factor = max(0.0, min(1.0, factor))
            return factor, ("widely written about" if factor >= 0.8 else None)
        # Nothing on record anywhere. Middling, not a penalty -- an unrated
        # place may simply be new to GoYo, and the hidden gems are in here too.
        return _UNRATED_PROMINENCE, None

    factor = min(1.0, math.log1p(n) / math.log1p(_PROMINENCE_SATURATION_RATINGS))
    reason = None
    if factor >= 0.85:
        reason = "one of the area's best-known spots"
    return factor, reason


def _quality_factor(candidate: Candidate) -> tuple[float, str | None]:
    if candidate.rating is None:
        return 0.5, None  # nothing on record -- no opinion, not a penalty

    # Bayesian ("IMDB-style") shrinkage toward a neutral prior, weighted by
    # _QUALITY_PRIOR_WEIGHT equivalent votes. This is what stops a 5.0 from
    # two people outranking a 4.6 from four hundred: with only a couple of
    # real votes the prior (a plain 3.5) dominates the blend and pulls the
    # estimate down toward neutral; with hundreds of real votes the prior
    # is swamped and the estimate converges on the raw rating. Example:
    # rating=5.0, n=2   -> (2*5.0 + 10*3.5) / 12  = 3.75 -> factor 0.75
    # rating=4.6, n=400 -> (400*4.6 + 10*3.5) / 410 = 4.57 -> factor 0.91
    n = max(candidate.num_ratings, 0)
    damped = (n * candidate.rating + _QUALITY_PRIOR_WEIGHT * _QUALITY_PRIOR_RATING) / (n + _QUALITY_PRIOR_WEIGHT)
    factor = max(0.0, min(1.0, damped / _QUALITY_MAX_RATING))

    reason = None
    if factor >= 0.75 and n >= _QUALITY_PRIOR_WEIGHT:
        # Gated on n as well as the factor -- a handful of 5-star votes can
        # coincidentally clear the factor threshold too, and calling that
        # "many visitors" would be a lie the traveller could catch.
        reason = "highly rated by many visitors"
    elif factor <= 0.35:
        reason = "mixed reviews"
    return factor, reason


# --------------------------------------------------------------------------
# opening-hour fit
# --------------------------------------------------------------------------

def _hours_fit_factor(candidate: Candidate, context: ScoreContext) -> tuple[float, str | None]:
    start_minute = _parse_hhmm(context.window[0])
    end_minute = _parse_hhmm(context.window[1])
    if start_minute is None or end_minute is None or end_minute <= start_minute:
        return 0.5, None  # malformed window -- no evidence either way, not a penalty
    window_length = end_minute - start_minute

    if candidate.hours is None:
        # Unattached hours read as open, matching hours.py's own rule for
        # "nothing on record" -- see build_weekly_hours. No reason text:
        # this is an absence of information, not a fact worth showing.
        return 1.0, None

    open_minutes = candidate.hours.open_minutes_in_window(context.weekday, start_minute, end_minute)
    fraction = max(0.0, min(1.0, open_minutes / window_length))

    reason = None
    if fraction >= 0.95:
        reason = "open for the whole window"
    elif fraction <= 0.25:
        reason = "only open briefly during this window"
    return fraction, reason


# --------------------------------------------------------------------------
# weather
# --------------------------------------------------------------------------

def _weather_factor(candidate: Candidate, context: ScoreContext) -> tuple[float, str | None]:
    value = candidate.weather_by_date.get(context.date)
    if value is None:
        return 0.5, None  # no forecast for this date -- no opinion, not a penalty

    value = max(0.0, min(1.0, value))
    reason = None
    if value >= 0.75:
        reason = "good weather fit"
    elif value <= 0.25:
        reason = "poor weather fit"
    return value, reason


# --------------------------------------------------------------------------
# cost fit
# --------------------------------------------------------------------------

# budget_level's full value set, per requirements.py: {"low", "medium",
# "high"} -- the app's own vocabulary. Do NOT add another scale here; a
# value outside this map (should never happen once requirements.py has
# normalized it) falls back to the neutral 0.5 rather than crashing.
_BUDGET_COST_FIT = {
    "low": 0.0,
    "medium": 0.5,
    "high": 1.0,
}


def _cost_fit_factor(candidate: Candidate, requirements: TripRequirements) -> tuple[float, str | None]:
    if not candidate.is_paid:
        return 1.0, None  # free always fits, whatever the budget

    factor = _BUDGET_COST_FIT.get(requirements.budget_level, 0.5)
    reason = "paid entry does not fit a low-budget trip" if factor <= 0.1 else None
    return factor, reason


# --------------------------------------------------------------------------
# proximity
# --------------------------------------------------------------------------

def _proximity_factor(distance_km: float) -> tuple[float, str | None]:
    # Smooth decay rather than a hard cutoff: 0 km scores 1.0, the factor
    # crosses ~0.5 at _PROXIMITY_HALF_SCORE_KM and keeps tapering (never
    # reaching exactly 0) as distance grows further -- monotonically
    # decreasing in distance, which is all "nearer outranks further" needs.
    distance_km = max(distance_km, 0.0)
    factor = _PROXIMITY_HALF_SCORE_KM / (_PROXIMITY_HALF_SCORE_KM + distance_km)
    reason = "close to your starting point" if distance_km <= 1.0 else None
    return factor, reason


# --------------------------------------------------------------------------
# uniqueness
# --------------------------------------------------------------------------

def _repeat_fraction(candidate: Candidate, context: ScoreContext) -> float:
    """How much of this candidate's character the day already has, 0..1.

    1.0 means everything it offers is already represented -- a second
    mountain peak on a day that has one. 0.5 means half of it is new.
    """
    own = set(candidate.category_names)
    if not own:
        return 0.0
    seen: set[str] = set()
    for chosen in context.chosen:
        seen.update(chosen.category_names)
    overlap = own & seen
    return len(overlap) / len(own) if overlap else 0.0


def _uniqueness_factor(
    candidate: Candidate, context: ScoreContext,
    requirements: TripRequirements | None = None,
) -> tuple[float, str | None]:
    # The second of the two variety mechanisms, and the one that actually
    # decided it: after the first of three same-category must-sees was
    # picked, this dropped the other two below places nobody had asked for.
    if requirements is not None and _asked_for(candidate, requirements):
        return 1.0, None

    candidate_categories = set(candidate.category_names)
    if not candidate_categories:
        return 1.0, None  # nothing to compare against -- can't be a duplicate

    chosen_categories: set[str] = set()
    for chosen in context.chosen:
        chosen_categories.update(chosen.category_names)
    if not chosen_categories:
        return 1.0, None

    overlap = candidate_categories & chosen_categories
    if not overlap:
        return 1.0, None

    # How much of THIS candidate's own category list is already covered by
    # something picked earlier today -- a candidate that is entirely
    # covered scores 0, a candidate that only partially overlaps loses
    # proportionally less, so a day is not four museums in a row.
    fraction_overlap = len(overlap) / len(candidate_categories)
    factor = 1.0 - fraction_overlap
    reason = "similar to something already picked for this day" if fraction_overlap >= 0.5 else None
    return factor, reason


# --------------------------------------------------------------------------
# shared helpers
# --------------------------------------------------------------------------

def _parse_hhmm(value: object) -> int | None:
    """Parse an "HH:MM" string into a 0..1439 minute-of-day, or None.

    Matches filtering.py's private copy of the same parser: a malformed
    window should read as "no evidence", never crash the scorer.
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
