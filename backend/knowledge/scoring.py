"""How notable an online place looks, and how much that is allowed to count.

Deliberately modest. None of this is a popularity rating and the module is
careful not to imply one: it is "how much evidence is there that people
consider this place significant", built only from what free structured data
actually says. GoYo's own numbers stay authoritative -- see `blend`.

Pure: no network, no database, no clock.
"""

from __future__ import annotations

import math
import os

from .types import ExternalPlace

# Wikipedia language editions. A place with articles in eighty languages is
# better known than one with two, but the difference between eighty and a
# hundred means very little -- hence the log, which saturates rather than
# letting a handful of world-famous sites dwarf everything else in a city.
_SITELINK_SATURATION = 40.0

# Categories a traveller plans a day around, versus ones that merely exist.
# Values are the fraction of the category component they earn, not a ranking
# of worth.
_CATEGORY_IMPORTANCE = {
    "castle": 1.0, "historic_landmark": 1.0, "monument": 0.95,
    "museum": 0.9, "palace": 1.0, "cathedral": 0.85, "church": 0.6,
    "gallery": 0.85, "park": 0.75, "garden": 0.75, "viewpoint": 0.8,
    "tourist_attraction": 0.8, "archaeological_site": 0.85,
    "square": 0.6, "street": 0.55, "bridge": 0.6, "beach": 0.75,
    "zoo": 0.8, "aquarium": 0.8, "theatre": 0.65, "library": 0.5,
}
_UNKNOWN_CATEGORY = 0.5

# What the score is made of. Weights sum to 1.0.
_WEIGHTS = {
    "prominence": 0.55,     # how widely the place is written about
    "category": 0.30,       # is this the kind of place a trip is built around
    "completeness": 0.15,   # did the source actually describe it
}

# How much the online view is allowed to move a candidate's standing. GoYo's
# own data is authoritative; this is a tie-breaker on top of it.
_DEFAULT_GOYO_WEIGHT = 0.70
_DEFAULT_ONLINE_WEIGHT = 0.30


def online_importance_score(place: ExternalPlace) -> float:
    """0..1. How significant the open data suggests this place is.

    NOT a popularity rating and never to be presented as one -- it is built
    from how widely a place is documented, not from anyone visiting it.
    """
    prominence = _prominence(place.sitelink_count)
    category = _CATEGORY_IMPORTANCE.get(
        (place.category or "").strip().lower(), _UNKNOWN_CATEGORY)
    completeness = _completeness(place)
    total = (_WEIGHTS["prominence"] * prominence
             + _WEIGHTS["category"] * category
             + _WEIGHTS["completeness"] * completeness)
    return round(max(0.0, min(1.0, total)), 4)


def _prominence(sitelink_count: int | None) -> float:
    count = max(0, int(sitelink_count or 0))
    if count <= 0:
        # Absent, not zero: a place Wikidata has no articles for is unmeasured,
        # so it sits at the neutral middle rather than at the bottom.
        return 0.5
    return min(1.0, math.log1p(count) / math.log1p(_SITELINK_SATURATION))


def _completeness(place: ExternalPlace) -> float:
    """How much the source actually said. A record with coordinates, a
    description and a category is more trustworthy than a bare name."""
    have = sum((
        place.lat is not None and place.lon is not None,
        bool((place.description or "").strip()),
        bool((place.category or "").strip()),
    ))
    return have / 3.0


def blend_weights() -> tuple[float, float]:
    """(goyo, online), configurable and always summing to 1.

    Env-tunable because the right balance is a judgement that will change as
    GoYo's own data thickens, and re-weighting should not need a code change.
    """
    try:
        goyo = float(os.getenv("GOYO_KNOWLEDGE_GOYO_WEIGHT", _DEFAULT_GOYO_WEIGHT))
        online = float(os.getenv("GOYO_KNOWLEDGE_ONLINE_WEIGHT", _DEFAULT_ONLINE_WEIGHT))
    except (TypeError, ValueError):
        goyo, online = _DEFAULT_GOYO_WEIGHT, _DEFAULT_ONLINE_WEIGHT
    total = goyo + online
    if total <= 0:
        return _DEFAULT_GOYO_WEIGHT, _DEFAULT_ONLINE_WEIGHT
    return goyo / total, online / total


def final_candidate_score(goyo_quality: float | None,
                          online_importance: float | None) -> float:
    """Combine what GoYo knows with what the open data suggests.

    Either side may be missing and neither absence is a penalty: a place GoYo
    has no quality signal for is carried by the online view, and a place the
    open data has never heard of is carried entirely by GoYo's own.
    """
    goyo_weight, online_weight = blend_weights()
    if goyo_quality is None and online_importance is None:
        return 0.0
    if goyo_quality is None:
        return round(max(0.0, min(1.0, online_importance)), 4)
    if online_importance is None:
        return round(max(0.0, min(1.0, goyo_quality)), 4)
    blended = goyo_weight * goyo_quality + online_weight * online_importance
    return round(max(0.0, min(1.0, blended)), 4)
