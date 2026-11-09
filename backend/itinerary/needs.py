"""What a traveller's stated needs mean, and what GoYo can honestly say
about them.

The wizard asks "Anything we should know?" (wheelchair accessible, no long
walks, vegetarian, vegan, halal; travel preferences add kosher, gluten-free
and no seafood). `requirements.py` lower-cases them into
`TripRequirements.mobility_needs` / `dietary_needs`. This module is the one
place that knows what each of them can be checked against:

  - GoYo's own `places` record NO accessibility and NO diet facts. A spot can
    therefore never be confirmed wheelchair accessible, and a spot that is
    itself a cafe or restaurant can never be confirmed vegan. Such spots are
    flagged, not filtered: with no data, a filter would empty every plan and
    be no more honest than the flag.
  - OpenStreetMap meal venues (osm_venues.py) carry `wheelchair=*` and
    `diet:*=*` tags on some venues. Only an explicit tag counts, either way:
    `yes`/`only`/`designated` confirms, `no` refuses, and `limited` or a
    missing tag is UNKNOWN. An unknown is never read as a yes -- that is the
    "unmeasured as zero" bug this codebase keeps having to unlearn.
  - "No long walks" is measured directly: travel_fn already returns each
    hop's distance.

Every stated need ends the plan with a verdict in `summarise`, including the
ones GoYo cannot check at all, so nothing the traveller asked for is dropped
without a word.

Pure module: standard library plus the sibling `types` module only (see
itinerary/types.py's module docstring).
"""

from __future__ import annotations

import math

from .types import Candidate, Day, TripRequirements

WHEELCHAIR = "wheelchair accessible"
NO_LONG_WALKS = "no long walks"

# Product choices, not standards: a hop longer than this, or one that would
# take the day's walking past the day cap, is timed by public transport
# instead. Named here so they can be tuned in one place.
MAX_WALK_LEG_KM = 1.0
MAX_WALK_DAY_KM = 3.0

# The mode a too-long walk is timed by -- the same one the wizard offers.
WALK_FALLBACK_MODE = "transit"

# Diet need (as requirements.py normalises it) -> the OSM `diet:<key>` tag.
# A diet need missing from here (e.g. "no seafood") has no OSM tag and is
# always unknown.
_DIET_TAGS = {
    "vegetarian": "vegetarian",
    "vegan": "vegan",
    "halal": "halal",
    "kosher": "kosher",
    "gluten-free": "gluten_free",
}

# Mobility needs this module can say something about. Anything else
# ("traveling with kids", or a value a later app build adds) is reported as
# not checked rather than silently ignored.
_KNOWN_MOBILITY = (WHEELCHAIR, NO_LONG_WALKS)

_CONFIRMS = {"yes", "only", "designated"}
_REFUSES = {"no"}

# GoYo categories whose spots are themselves somewhere to eat or drink, so a
# diet need applies to the spot too. Compared lower-cased.
_FOOD_CATEGORIES = {"restaurant", "cafe", "bar", "pub", "fast food", "bakery"}


# --------------------------------------------------------------------------
# which needs apply where
# --------------------------------------------------------------------------

def meal_needs(requirements: TripRequirements) -> list[str]:
    """Needs a place to eat is checked against: every diet need OSM has a tag
    for, plus wheelchair access. A diet need with no tag ("no seafood") is
    left out -- nothing could ever confirm it, and summarise() already says
    so once for the whole plan rather than on every meal. Order is stable
    (diet first) so notes read the same way every time."""
    out = [need for need in requirements.dietary_needs if need in _DIET_TAGS]
    if WHEELCHAIR in requirements.mobility_needs:
        out.append(WHEELCHAIR)
    return out


def limits_walking(requirements: TripRequirements) -> bool:
    """True when hops are walked AND the traveller asked for short walks. On
    every other mode the only walking is the fixed parking-to-door buffer
    and the walk to a place to eat."""
    return (requirements.travel_mode == "walking"
            and NO_LONG_WALKS in requirements.mobility_needs)


def too_far_to_walk(distance_km: float, walked_km: float) -> bool:
    """Whether this hop breaks the per-hop cap or the day's walking total.

    A distance that is not a finite number is too far: an unmeasured hop
    cannot be shown to be a short one, and NaN would pass every `>` below."""
    if not isinstance(distance_km, (int, float)) or not math.isfinite(distance_km):
        return True
    return (distance_km > MAX_WALK_LEG_KM
            or walked_km + distance_km > MAX_WALK_DAY_KM)


def spot_unverified(candidate: Candidate, requirements: TripRequirements) -> list[str]:
    """The stated needs a GoYo spot cannot be confirmed against -- which is
    all of the ones that apply to it, because `places` records none."""
    out: list[str] = []
    if WHEELCHAIR in requirements.mobility_needs:
        out.append(WHEELCHAIR)
    categories = {name.strip().lower() for name in candidate.category_names}
    if categories & _FOOD_CATEGORIES:
        out = [need for need in requirements.dietary_needs if need in _DIET_TAGS] + out
    return out


# --------------------------------------------------------------------------
# venue verdicts
# --------------------------------------------------------------------------

def venue_verdict(venue: dict, need: str) -> str | None:
    """"yes" when the venue's OSM tags confirm the need, "no" when they
    explicitly refuse it, None when they say nothing usable (which is most
    venues). Never raises on a venue dict missing the tag keys -- an entry
    cached before those keys existed reads as unknown."""
    if need == WHEELCHAIR:
        return _tag_verdict(venue.get("wheelchair"))

    key = _DIET_TAGS.get(need)
    if key is None:
        return None
    diet = venue.get("diet")
    diet = diet if isinstance(diet, dict) else {}
    verdict = _tag_verdict(diet.get(key))
    if verdict is not None:
        return verdict
    cuisines = _cuisines(venue.get("cuisine"))
    if key in ("vegan", "vegetarian") and key in cuisines:
        return "yes"
    if key == "vegetarian":
        # Food that is vegan is vegetarian, so confirmed vegan options are
        # confirmed vegetarian ones. The reverse does not hold.
        if _tag_verdict(diet.get("vegan")) == "yes" or "vegan" in cuisines:
            return "yes"
    return None


def confirmed_count(venue: dict, wanted: list[str]) -> int:
    return sum(1 for need in wanted if venue_verdict(venue, need) == "yes")


def refuses_any(venue: dict, wanted: list[str]) -> bool:
    return any(venue_verdict(venue, need) == "no" for need in wanted)


def _tag_verdict(value: object) -> str | None:
    if not isinstance(value, str):
        return None
    # A multi-valued tag ("yes;limited") is only as good as its weakest part.
    parts = {p.strip().lower() for p in value.split(";") if p.strip()}
    if not parts:
        return None
    if parts & _REFUSES:
        return "no"
    if parts <= _CONFIRMS:
        return "yes"
    return None


def _cuisines(value: object) -> set[str]:
    if not isinstance(value, str):
        return set()
    return {p.strip().lower() for p in value.split(";") if p.strip()}


# --------------------------------------------------------------------------
# the plan's verdict on every stated need
# --------------------------------------------------------------------------

def summarise(requirements: TripRequirements, days: list[Day]) -> list[dict]:
    """One `{need, status, note}` per stated need, for `Plan.summary["needs"]`.

    status is one of:
      applied          -- the plan was shaped by it, from measured data
      verified         -- every place it applies to is confirmed by data
      partly_verified  -- some are confirmed, the rest are flagged
      not_verified     -- nothing could be confirmed; check before going
    """
    stated: list[str] = []
    for need in list(requirements.mobility_needs) + list(requirements.dietary_needs):
        if need not in stated:
            stated.append(need)

    legs = [leg for day in days for leg in day.legs if leg.kind in ("spot", "meal")]
    out = []
    for need in stated:
        if need == NO_LONG_WALKS:
            out.append(_walking_verdict(requirements))
            continue
        checkable = need == WHEELCHAIR or (
            need in _DIET_TAGS and need in requirements.dietary_needs)
        if not checkable:
            out.append(_uncheckable(need))
            continue
        out.append(_checked_verdict(need, legs, requirements))
    return out


def _walking_verdict(requirements: TripRequirements) -> dict:
    mode = requirements.travel_mode
    if mode == "walking":
        return {"need": NO_LONG_WALKS, "status": "applied",
                "note": (f"No long walks: each walk is kept to {MAX_WALK_LEG_KM:g} km or less, "
                         f"and the day's walking to {MAX_WALK_DAY_KM:g} km. Other hops are timed "
                         "by public transport, which GoYo can't confirm runs there. The walk "
                         "to a place to eat is measured in a straight line, so it can be a "
                         "little longer.")}
    # Off foot nothing in the plan is changed for it, so it is not "applied":
    # the walk from parking or a stop, and to a place to eat, is not measured.
    return {"need": NO_LONG_WALKS, "status": "not_verified",
            "note": "No long walks: GoYo doesn't measure the walk from parking or a "
                    "stop, or to a place to eat, so check before you go."}


def _uncheckable(need: str) -> dict:
    return {"need": need, "status": "not_verified",
            "note": f"{_label(need)}: GoYo can't check this yet, so the plan doesn't "
                    "take it into account."}


def _checked_verdict(need: str, legs: list, requirements: TripRequirements) -> dict:
    confirmed = sum(1 for leg in legs if need in leg.verified_needs)
    unconfirmed = sum(1 for leg in legs if need in leg.unverified_needs)
    total = confirmed + unconfirmed
    label = _label(need)

    if need == WHEELCHAIR:
        # Routing never knows about steps or kerbs, so even a fully
        # confirmed plan says so when the hops are walked.
        tail = (" Walking routes aren't checked for steps or kerbs."
                if requirements.travel_mode == "walking" else "")
        if confirmed and not unconfirmed:
            return {"need": need, "status": "verified",
                    "note": f"{label}: every place in this plan is listed as wheelchair "
                            "accessible on OpenStreetMap." + tail}
        if confirmed:
            return {"need": need, "status": "partly_verified",
                    "note": f"{label}: {confirmed} of {total} places are listed as wheelchair "
                            "accessible on OpenStreetMap. GoYo doesn't record step-free "
                            "access for its own spots, so check the rest before you go." + tail}
        return {"need": need, "status": "not_verified",
                "note": f"{label}: GoYo doesn't record step-free access for its spots, and "
                        "no place to eat here is listed as accessible, so none is confirmed. "
                        "Check before you go." + tail}

    if total == 0:
        return {"need": need, "status": "not_verified",
                "note": f"{label}: this plan has no named place to eat, so nothing was "
                        "checked."}
    if unconfirmed == 0:
        return {"need": need, "status": "verified",
                "note": f"{label}: every place to eat is listed as {need} on OpenStreetMap."}
    if confirmed:
        return {"need": need, "status": "partly_verified",
                "note": f"{label}: {confirmed} of {total} places to eat are listed as {need} "
                        "on OpenStreetMap. The others aren't confirmed, so check before "
                        "you go."}
    return {"need": need, "status": "not_verified",
            "note": f"{label}: no place to eat in this plan is confirmed as {need}. "
                    "Check before you go."}


def _label(need: str) -> str:
    return need[:1].upper() + need[1:]
