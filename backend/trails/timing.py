"""How long a hike takes: base walking pace, climb, then terrain.

    minutes = (km / 4.5 * 60 + gain_m / 10) * terrain_factor

The climb term is Naismith's rule, 10 minutes per 100 m of ascent; descent
is ignored, as in Naismith. The terrain factor scales the whole walk,
because rough ground slows the flat stretches as well as the climbs.
"""

from __future__ import annotations

import math

# Documented copy of itinerary/travel_time.py's WALKING_KMH, keep in sync by
# hand: a hike and an itinerary walk should agree on the base pace, and
# trails/ does not import from itinerary/ (doctrine rule 1).
WALKING_KMH = 4.5
CLIMB_MIN_PER_100M = 10
TERRAIN_FACTORS = {"normal": 1.0, "rough": 1.2, "very_rough": 1.5}


def normalise_terrain(value) -> str:
    """A known terrain class, or "normal" for anything else (doctrine rule
    2: an unrecognised value degrades to the default, it does not fail)."""
    if not isinstance(value, str):
        return "normal"
    key = value.strip().lower().replace(" ", "_").replace("-", "_")
    return key if key in TERRAIN_FACTORS else "normal"


def _measured(value) -> bool:
    return (isinstance(value, (int, float)) and not isinstance(value, bool)
            and math.isfinite(value) and value >= 0)


def hike_minutes(distance_m, gain_m, terrain) -> int | None:
    """Whole minutes, rounded up and at least 1, or None when the distance
    or the climb is unknown. A route without a measured climb must show no
    time rather than the flat-ground figure (recurring bug shape 1)."""
    if not _measured(distance_m) or not _measured(gain_m):
        return None
    factor = TERRAIN_FACTORS[normalise_terrain(terrain)]
    minutes = ((distance_m / 1000) / WALKING_KMH * 60
               + gain_m / 100 * CLIMB_MIN_PER_100M) * factor
    # Rounded to a microminute first so float dust (0.1 * 3 * 10 is
    # 3.0000000000000004) cannot ceil a whole minute up to the next.
    return max(1, math.ceil(round(minutes, 6)))
