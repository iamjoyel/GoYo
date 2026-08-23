"""Travel attributes GoYo can honestly derive about a place.

The places table is the factual source of truth for the whole planner, so
nothing here invents a number. Every value below is computed from something
real that already exists in the database: how many people saved a place, how
many completed a visit to it, how many rated it, and how long its category
usually takes.

That constraint is also why this module is smaller than the wishlist it comes
from. A "tourist level" derived from how many GoYo users saved somewhere is a
real measurement, honestly scoped. A subcategory or a price band guessed from
a description would be a model's opinion wearing the costume of a fact, and
this is the one table in the system that must not contain any of those — an
admin types those in, or they stay empty.

Pure functions: numbers in, numbers out, no database. The sweep that applies
them lives in main.py, where the queries belong.
"""

from __future__ import annotations

import math

# --------------------------------------------------------------------------
# Tuning. Judgement calls; the tests assert ordering and bounds, never these
# exact values, so they can be retuned without a test rewrite.
# --------------------------------------------------------------------------

# A save is a stronger statement than a rating (you chose to keep it) and a
# completed visit stronger still (you actually went).
_SAVE_WEIGHT = 3.0
_VISIT_WEIGHT = 4.0
_RATING_WEIGHT = 1.0

# Ratings below which "well liked" is not a claim worth making, and the top of
# the scale, so a rating can be read as a 0..1 quality.
_RATING_FLOOR = 2.5
_RATING_CEILING = 5.0

# Visits needed before observed dwell times outweigh the category default.
_DWELL_CONFIDENCE = 25

# Beyond this, a recorded "visit length" is somebody who left the app open,
# not a measurement of the place.
_MAX_CREDIBLE_VISIT_MINUTES = 300

# Fallback when a place has no category to borrow a default from.
_DEFAULT_VISIT_MINUTES = 60


def derive_popularity_score(*, saves: int, visits: int, num_ratings: int,
                            area_max: float) -> float:
    """How much attention this place gets, relative to its own area.

    Relative on purpose: fifty ratings is a landmark in a small town and a
    footnote in London, and a trip only ever ranks places against others in
    the same area. A global scale would quietly make every small destination
    look like it had nothing worth seeing.
    """
    engagement = (max(0, saves) * _SAVE_WEIGHT
                  + max(0, visits) * _VISIT_WEIGHT
                  + max(0, num_ratings) * _RATING_WEIGHT)
    if area_max <= 0:
        # Nothing in this area has any engagement yet, so nothing is more
        # popular than anything else. Zero, not an error and not a guess.
        return 0.0

    # A share of the area's busiest place, so the busiest place scores 1.0 and
    # everything else sits below it. An earlier version divided by
    # (engagement + area_max), which looked like a reasonable saturating curve
    # and was not: area_max IS the largest engagement in the area, so nothing
    # could ever exceed 0.5, the whole scale was squashed into its bottom half
    # and "very_touristy" was unreachable for every place in every area.
    share = engagement / max(area_max, 1.0)

    # Square-rooted so the low end spreads out: the interesting distinction is
    # between "nobody goes" and "a few people go", not between the two busiest
    # places in town, and a linear share leaves everything below the leader
    # bunched together.
    return _clamp(math.sqrt(min(share, 1.0)))


def derive_hidden_gem_score(*, rating: float | None, popularity: float) -> float:
    """Well liked, and not yet busy — "worth finding".

    Both halves matter. Somewhere quiet BECAUSE it is mediocre is not a hidden
    gem, it is just quiet, and a traveller sent there on that basis would
    rightly feel misled.
    """
    if rating is None:
        # No opinion on record. Middling, not a claim in either direction.
        return 0.5
    quality = _clamp((rating - _RATING_FLOOR) / (_RATING_CEILING - _RATING_FLOOR))
    return _clamp(quality * (1.0 - _clamp(popularity)))


def derive_tourist_level(popularity: float) -> str:
    """A band, not a number.

    A decimal here would imply a precision the underlying counts do not have —
    with a few dozen users, "0.62 touristy" is arithmetic pretending to be
    measurement. Three honest bands say as much and claim less.
    """
    popularity = _clamp(popularity)
    if popularity >= 0.66:
        return "very_touristy"
    if popularity >= 0.20:
        return "popular"
    return "off_the_beaten_path"


def derive_visit_minutes(*, category_default: int | None,
                         observed: list[int]) -> int:
    """How long to allow for this place.

    Starts at the category's own default and moves toward what visitors
    actually did, in proportion to how many of them there have been: a handful
    of visits is noise, a run of them is knowledge.
    """
    base = category_default if category_default and category_default > 0 \
        else _DEFAULT_VISIT_MINUTES
    credible = [m for m in observed
                if isinstance(m, (int, float)) and 0 < m <= _MAX_CREDIBLE_VISIT_MINUTES]
    if not credible:
        return int(base)

    measured = sum(credible) / len(credible)
    trust = min(1.0, len(credible) / _DWELL_CONFIDENCE)
    return int(round(base * (1 - trust) + measured * trust))


def _clamp(value: float) -> float:
    return max(0.0, min(1.0, value))
