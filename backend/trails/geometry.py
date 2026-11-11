"""Route geometry: length, simplification, resampling and elevation gain.

A point is a tuple `(lat, lon)` or `(lat, lon, ele)`. Everything here only
reads the first two values for position, so a GPX point with a height and
an OSM node without one can share a path.
"""

from __future__ import annotations

import math

# Documented copy of knowledge/matching.py's haversine_km, keep in sync by
# hand (in metres here, and without its None handling: a route point is never
# unknown). trails/ stays self-contained, as itinerary/ does, so it is not
# imported from there (doctrine rule 1).
_EARTH_RADIUS_M = 6_371_000.0


def haversine_m(a, b) -> float:
    """Great-circle distance in metres between two points."""
    phi1, phi2 = math.radians(a[0]), math.radians(b[0])
    d_phi = math.radians(b[0] - a[0])
    d_lambda = math.radians(b[1] - a[1])
    h = (math.sin(d_phi / 2) ** 2
         + math.cos(phi1) * math.cos(phi2) * math.sin(d_lambda / 2) ** 2)
    return 2 * _EARTH_RADIUS_M * math.asin(min(1.0, math.sqrt(h)))


def path_length_m(points) -> float:
    return sum(haversine_m(a, b) for a, b in zip(points, points[1:]))


def _project(points):
    """Metres on a flat plane centred on the path. A route is a few km at
    most, so an equirectangular projection is well inside a 3 m tolerance
    and much cheaper than measuring every offset on the sphere."""
    lat0 = math.radians(sum(p[0] for p in points) / len(points))
    k = math.cos(lat0)
    r = _EARTH_RADIUS_M
    return [(math.radians(p[1]) * k * r, math.radians(p[0]) * r) for p in points]


def _segment_offset(p, a, b) -> float:
    """Distance from p to the segment a-b (not the infinite line, so a path
    that doubles back on itself keeps its turning point)."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    seg2 = dx * dx + dy * dy
    if seg2 == 0.0:
        return math.hypot(p[0] - a[0], p[1] - a[1])
    t = max(0.0, min(1.0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / seg2))
    return math.hypot(p[0] - (a[0] + t * dx), p[1] - (a[1] + t * dy))


_TIE_M = 0.01


def _douglas_peucker(xy, tolerance_m: float) -> list[int]:
    # An explicit stack, not recursion: a 20,000-point GPX that barely bends
    # would otherwise recurse past Python's default limit.
    keep = [False] * len(xy)
    keep[0] = keep[-1] = True
    stack = [(0, len(xy) - 1)]
    while stack:
        first, last = stack.pop()
        if last - first < 2:
            continue
        worst, worst_i = -1.0, -1
        mid = (first + last) / 2
        for i in range(first + 1, last):
            d = _segment_offset(xy[i], xy[first], xy[last])
            # Offsets within a centimetre are equally significant, so the
            # one nearest the middle wins. Splitting at the first of many
            # equal offsets (a regular zigzag, GPS jitter on a straight
            # walk) peels one point per pass and makes the whole run
            # quadratic: 2,500 points took 9 s before this.
            if d > worst + _TIE_M or (
                    d >= worst - _TIE_M and abs(i - mid) < abs(worst_i - mid)):
                worst, worst_i = max(d, worst), i
        if worst > tolerance_m:
            keep[worst_i] = True
            stack.append((first, worst_i))
            stack.append((worst_i, last))
    return [i for i, k in enumerate(keep) if k]


def simplify(points, tolerance_m: float = 3.0, max_points: int = 2000) -> list:
    """Douglas-Peucker, keeping the endpoints and the original point tuples.

    When the result still has more than `max_points` (a long, wiggly GPX),
    the tolerance is raised step by step until it fits: the stored path is
    capped so a route stays around 40 KB on the wire.
    """
    pts = list(points)
    if len(pts) <= 2:
        return pts
    max_points = max(2, int(max_points))
    xy = _project(pts)
    tolerance = tolerance_m
    for _ in range(80):
        kept = _douglas_peucker(xy, tolerance)
        if len(kept) <= max_points:
            return [pts[i] for i in kept]
        # 1.5x rather than doubling, so the cap is met without throwing away
        # far more detail than it needed to.
        tolerance *= 1.5
    # Unreachable in practice (80 steps of 1.5x passes any Earth distance),
    # but a stride guarantees the cap rather than trusting that.
    step = math.ceil((len(pts) - 1) / (max_points - 1))
    return pts[::step][: max_points - 1] + [pts[-1]]


def resample(points, every_m: float = 25.0, max_samples: int = 300) -> list:
    """Evenly spaced `(lat, lon)` samples along the path, both ends included.

    Spacing is at most `every_m`, widened only when the path would need more
    than `max_samples` (300 = three elevation calls of 100).
    """
    pts = list(points)
    if not pts:
        return []
    total = path_length_m(pts)
    if total <= 0.0 or len(pts) == 1:
        return [(pts[0][0], pts[0][1])]
    max_samples = max(2, int(max_samples))
    segments = min(max_samples - 1, max(1, math.ceil(total / every_m)))
    step = total / segments

    out = [(pts[0][0], pts[0][1])]
    target = step
    walked = 0.0
    for a, b in zip(pts, pts[1:]):
        seg = haversine_m(a, b)
        while seg > 0.0 and len(out) < segments and target <= walked + seg:
            t = (target - walked) / seg
            out.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
            target += step
        walked += seg
    out.append((pts[-1][0], pts[-1][1]))
    return out


def is_height(value) -> bool:
    """A real, finite number. bool is excluded: True is an int to Python but
    never a height."""
    return (isinstance(value, (int, float)) and not isinstance(value, bool)
            and math.isfinite(value))


def elevation_gain_m(elevations, hysteresis_m: float = 2.0) -> float | None:
    """Total climb, counting a rise only once it passes the hysteresis.

    DEM heights on flat ground wobble by a metre or two, and summing every
    positive step would turn a level walk into phantom climb. A climb starts
    when the height rises more than `hysteresis_m` above the last low, and
    ends (and is banked, from that low to its peak) when the height falls
    more than `hysteresis_m` below the peak.

    None when any height is missing or not finite, or there are none: an
    unmeasured climb is not a flat one (recurring bug shape 1).
    """
    values = list(elevations)
    if not values or not all(is_height(v) for v in values):
        return None
    gain = 0.0
    low = peak = float(values[0])
    climbing = False
    for v in values[1:]:
        if climbing:
            if v > peak:
                peak = v
            elif peak - v > hysteresis_m:
                gain += peak - low
                climbing = False
                low = v
        else:
            if v < low:
                low = v
            elif v - low > hysteresis_m:
                climbing = True
                peak = v
    if climbing:
        gain += peak - low
    return gain
