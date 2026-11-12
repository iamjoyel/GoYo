"""Heights along a route: the GPX's own, or the Open-Meteo Elevation API.

Open-Meteo is free with no key (Copernicus DEM, 90 m) and takes up to 100
points per call. It is only ever called from an admin preview, never while
a traveller waits. Its terms are free for non-commercial use: whether GoYo
needs the paid tier is the owner's call, flagged in the design.
"""

from __future__ import annotations

from trails.geometry import is_height, resample

OPEN_METEO_ELEVATION_URL = "https://api.open-meteo.com/v1/elevation"

# The API's documented per-call limit.
_BATCH = 100
# Three calls at most per route (resample caps samples at 300), so a slow
# afternoon costs the admin half a minute, not an open-ended wait.
_TIMEOUT_S = 10


def has_own_elevations(points) -> bool:
    """True when every point carries a finite height (a GPX with <ele>)."""
    pts = list(points)
    return bool(pts) and all(len(p) >= 3 and is_height(p[2]) for p in pts)


def lookup_elevations(points, http_get) -> list[float] | None:
    """One height per point, in order, or None if anything went wrong.

    A partial profile is worse than none: the climb over two of three
    batches would be reported as the whole route's climb. So one failed
    batch, an exception, a body of the wrong shape or a count that does not
    match the points sent all return None, and the route saves without a
    time.
    """
    pts = list(points)
    if not pts:
        return None
    heights: list[float] = []
    for start in range(0, len(pts), _BATCH):
        batch = pts[start:start + _BATCH]
        params = {
            "latitude": ",".join(f"{p[0]:.5f}" for p in batch),
            "longitude": ",".join(f"{p[1]:.5f}" for p in batch),
        }
        try:
            body = http_get(OPEN_METEO_ELEVATION_URL, params=params,
                            timeout=_TIMEOUT_S)
        except Exception:
            # The caller's transport, whatever it raises, is a failed lookup.
            return None
        if not isinstance(body, dict):
            return None
        values = body.get("elevation")
        if not isinstance(values, list) or len(values) != len(batch):
            return None
        if not all(is_height(v) for v in values):
            return None
        heights.extend(float(v) for v in values)
    return heights


def profile_for(points, http_get) -> list[float] | None:
    """The route's height profile: its own heights when every point has one,
    otherwise DEM heights sampled about every 25 m along it."""
    pts = list(points)
    if has_own_elevations(pts):
        return [float(p[2]) for p in pts]
    return lookup_elevations(resample(pts), http_get)
