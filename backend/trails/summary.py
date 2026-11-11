"""The one place a route's stored path and stats are worked out.

OSM import, GPX upload, a pasted line and a drawn one all end here, so the
card's distance, climb and time mean the same thing whichever way the admin
made the route.
"""

from __future__ import annotations

from trails.elevation import has_own_elevations, lookup_elevations
from trails.geometry import (
    elevation_gain_m,
    is_height,
    path_length_m,
    resample,
    simplify,
)
from trails.timing import hike_minutes, normalise_terrain

# 7 dp is the precision places are stored at (about 1 cm); a decimetre is
# far finer than any GPS fix or DEM cell, so heights carry one decimal.
_COORD_DP = 7
_ELE_DP = 1


def summarise(points, terrain, http_get) -> dict:
    """`path` (simplified `[[lat, lon, ele|None]]`), `distance_m`,
    `elevation_gain_m`, `duration_min`, `terrain` and `elevation_source`.

    Distance and climb are measured on the points as given, before
    simplifying: dropping the wiggles shortens a path, and the stored line
    is for drawing, not measuring. When heights cannot be had, climb, time
    and source are None and the route still saves with its distance.
    """
    pts = list(points)
    if len(pts) < 2:
        raise ValueError("A route needs at least 2 points")
    terrain = normalise_terrain(terrain)

    if has_own_elevations(pts):
        profile = [float(p[2]) for p in pts]
        source = "gpx"
    else:
        profile = lookup_elevations(resample(pts), http_get)
        source = "dem" if profile is not None else None

    length = path_length_m(pts)
    gain = elevation_gain_m(profile) if profile is not None else None

    path = []
    for p in simplify(pts):
        ele = p[2] if len(p) >= 3 and is_height(p[2]) else None
        path.append([round(p[0], _COORD_DP), round(p[1], _COORD_DP),
                     round(float(ele), _ELE_DP) if ele is not None else None])

    return {
        "path": path,
        "distance_m": int(round(length)),
        "elevation_gain_m": int(round(gain)) if gain is not None else None,
        # Timed on the unrounded climb and distance, so rounding for display
        # never shifts the minute.
        "duration_min": hike_minutes(length, gain, terrain),
        "terrain": terrain,
        "elevation_source": source,
    }
