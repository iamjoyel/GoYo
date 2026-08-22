"""Day clustering and within-day route ordering (Task C6).

The legacy engine walked greedily from the trip's base to whichever
unvisited spot was nearest, one hop at a time. That zig-zags across a city
-- the greedy choice at hop 3 routinely strands the walk on the wrong side
of town for hop 4 -- and burns the day's clock in traffic instead of at
places. This module replaces that with two separate, PURE steps:

    1. cluster_points -- decide WHICH places belong on the same day, by
       geographic proximity (k = number of trip days).
    2. order_route     -- decide the VISITING ORDER within one day, via a
       nearest-neighbour seed improved by 2-opt until no swap helps.

Both functions operate on plain (lat, lon) tuples and return point
INDICES only -- no Candidate, no TripRequirements, no I/O. That is what
makes them unit-testable without building a single Candidate, and reusable
by any future caller that just has coordinates. Wiring these into the
actual scheduling pipeline (attaching place_ids, respecting must-see pins,
day capacity, etc.) is scheduling.py's job, not this module's.

Like the rest of `itinerary/`, this module may not import main.py,
FastAPI, SQLAlchemy or Pydantic -- standard library only -- and uses a
locally implemented haversine rather than importing main.py's (see
itinerary/types.py's module docstring for why the whole package holds to
that rule).
"""

from __future__ import annotations

import math

# Great-circle radius, matching main.py's own calculate_haversine_km and
# the other itinerary/ modules that need distance (e.g. filtering.py) --
# each keeps its own copy rather than importing main.py, see module
# docstring above.
_EARTH_RADIUS_KM = 6371.0

# k-means and 2-opt are both iterative local-search loops with no analytic
# termination bound -- a pathological or heavily-tied input could in
# principle keep reassigning/re-swapping forever. These caps are generous
# for what this module actually sees (a handful of candidate places per
# trip day) while guaranteeing every call returns. "Must terminate" is a
# hard constraint on this module, so both loops are bounded even though a
# real input is expected to converge in a handful of passes.
_MAX_KMEANS_ITERATIONS = 50
_MAX_TWO_OPT_PASSES = 50

# Floating-point noise guard: a 2-opt swap only counts as "improving" if it
# beats the current best by more than this, so the loop can't spend a pass
# re-discovering a "swap" that only moves the total in the last bit of a
# float, and can't loop forever chasing zero-length improvements.
_MIN_IMPROVEMENT_KM = 1e-9


def cluster_points(points: list[tuple[float, float]], k: int) -> list[list[int]]:
    """Group point indices into at most `k` geographic clusters.

    Deterministic k-means over haversine distance. Centroids are seeded by
    farthest-point sampling (start at index 0, then repeatedly add
    whichever remaining point is farthest from the centroids already
    chosen) instead of the usual random init -- that keeps the result
    reproducible with no seed to manage, and it is also exactly what is
    needed to stop two tight, far-apart groups of points from being merged
    into one cluster: the sampling drops an initial centroid into each
    well-separated group before k-means ever starts iterating.

    Degenerate inputs are all handled without raising:
      - empty `points`             -> [].
      - k <= 0                     -> clamped up to 1. A non-empty input
                                       still has to land somewhere; zero
                                       clusters would just silently drop
                                       every point, which is worse than
                                       clamping.
      - k >= len(points)           -> each point becomes its own singleton
                                       cluster, in input order. This
                                       function never pads with empty
                                       clusters to reach exactly k -- "at
                                       most k" is the contract, and a
                                       caller that needs exactly k groups
                                       (e.g. one per trip day) is
                                       responsible for padding itself.
      - identical/duplicate points -> cluster fine; zero-distance points
                                       just always end up in the same
                                       cluster, which is the only sane
                                       answer for them.

    The k-means loop itself is capped at _MAX_KMEANS_ITERATIONS passes, so
    even an input that keeps reassigning points on every pass (extremely
    unlikely outside contrived ties) cannot hang -- it just returns
    whatever the last pass settled on.
    """
    if not points:
        return []

    n = len(points)
    effective_k = max(1, min(k, n))

    if effective_k >= n:
        # One point per cluster -- nothing to iterate on, and it sidesteps
        # k-means ever having more centroids than points to assign.
        return [[i] for i in range(n)]

    centroid_indices = _farthest_point_seed(points, effective_k)
    centroids = [points[i] for i in centroid_indices]

    assignment = [-1] * n
    clusters: list[list[int]] = [[] for _ in range(effective_k)]

    for _ in range(_MAX_KMEANS_ITERATIONS):
        clusters = [[] for _ in range(effective_k)]
        changed = False
        for i, point in enumerate(points):
            nearest = min(
                range(effective_k),
                key=lambda c: _haversine_km(
                    point[0], point[1], centroids[c][0], centroids[c][1]
                ),
            )
            if assignment[i] != nearest:
                changed = True
            assignment[i] = nearest
            clusters[nearest].append(i)

        if not changed:
            break  # stable partition -- further passes would repeat this one

        centroids = [
            _centroid(points, members) if members else centroids[c]
            for c, members in enumerate(clusters)
        ]

    # "At most k" is the contract, not "exactly k" -- a cluster that ended
    # up with no points (every point was nearer to some other centroid,
    # which can happen once points repeat) is dropped rather than
    # returned as an empty list for the caller to trip over.
    return [members for members in clusters if members]


def order_route(
    points: list[tuple[float, float]],
    start: tuple[float, float],
    end: tuple[float, float] | None = None,
    fixed: set[int] | None = None,
) -> list[int]:
    """Return a visiting order (point indices) for one day's places.

    Built in two steps:
      1. A nearest-neighbour seed from `start`: repeatedly hop to whichever
         unvisited point is closest to wherever the walk currently is.
      2. 2-opt improvement: repeatedly try reversing a sub-segment of the
         route, keep the reversal whenever it strictly shortens the total
         (start -> ... -> end, or start -> ... open-ended when `end` is
         None), and stop the moment a full pass finds no improving swap.

    `end`, when given, is not a point to visit -- it is where the day's
    route must finish (e.g. the traveller's lodging, or the next day's
    start). Because the 2-opt objective includes the start->first and
    last->end legs, the search naturally favours routes that finish near
    `end`, without `end` ever appearing in the returned index list. When
    `end` is None the route is open-ended -- only the start->first leg is
    scored, and the walk is free to finish wherever is cheapest.

    `fixed` names indices that must be visited. This function never drops
    ANY point regardless of what is passed here -- ordering is all it ever
    does -- so `fixed` has no effect on the result today; it exists so
    callers (and a future scheduling stage that DOES have to consider
    dropping something under time pressure) can pass the same set through
    this function's signature without special-casing it first. Documented
    here rather than left for someone to discover by reading the body.

    2-opt is capped at _MAX_TWO_OPT_PASSES full passes, so even an input
    with many exactly-tied swaps (which could otherwise let the search
    oscillate) is guaranteed to terminate.
    """
    del fixed  # accepted for API shape/forward-compat only -- see docstring

    if not points:
        return []

    route = _nearest_neighbour_seed(points, start)
    route = _two_opt(route, points, start, end)
    return route


# --------------------------------------------------------------------------
# clustering internals
# --------------------------------------------------------------------------

def _farthest_point_seed(points: list[tuple[float, float]], k: int) -> list[int]:
    """Pick k point indices as initial centroids via farthest-point sampling.

    Deterministic alternative to random k-means++ seeding: start at index 0
    (arbitrary but fixed, so the result is reproducible), then repeatedly
    add whichever remaining point is farthest (by haversine) from the
    centroids already chosen. Ties (e.g. among identical points) resolve to
    the lowest index, since `>` only replaces the running best on a strict
    improvement -- another reason results never vary between calls.
    """
    chosen = [0]
    while len(chosen) < k:
        best_index = None
        best_distance = -1.0
        for i, point in enumerate(points):
            if i in chosen:
                continue
            nearest_chosen_distance = min(
                _haversine_km(point[0], point[1], points[c][0], points[c][1])
                for c in chosen
            )
            if nearest_chosen_distance > best_distance:
                best_distance = nearest_chosen_distance
                best_index = i
        chosen.append(best_index)
    return chosen


def _centroid(
    points: list[tuple[float, float]], member_indices: list[int]
) -> tuple[float, float]:
    """Plain arithmetic-mean centroid of the given member points.

    A true spherical centroid would be more correct at planetary scale, but
    a trip day's candidates span at most a city -- the mean of lat/lon is
    an adequate stand-in at that scale, and staying with plain arithmetic
    keeps this dependency-free and easy to reason about.
    """
    lat = sum(points[i][0] for i in member_indices) / len(member_indices)
    lon = sum(points[i][1] for i in member_indices) / len(member_indices)
    return (lat, lon)


# --------------------------------------------------------------------------
# routing internals
# --------------------------------------------------------------------------

def _nearest_neighbour_seed(
    points: list[tuple[float, float]], start: tuple[float, float]
) -> list[int]:
    """Greedy walk: repeatedly hop to whichever unvisited point is nearest
    to wherever the walk currently stands. Bounded by len(points) -- one
    point is removed from `remaining` each iteration -- so this always
    terminates.
    """
    remaining = list(range(len(points)))
    route: list[int] = []
    current = start
    for _ in range(len(points)):
        nearest = min(
            remaining,
            key=lambda i: _haversine_km(current[0], current[1], points[i][0], points[i][1]),
        )
        route.append(nearest)
        remaining.remove(nearest)
        current = points[nearest]
    return route


def _route_length(
    route: list[int],
    points: list[tuple[float, float]],
    start: tuple[float, float],
    end: tuple[float, float] | None,
) -> float:
    """Total distance of start -> points[route[0]] -> ... -> (end, if given)."""
    if not route:
        return 0.0
    total = _haversine_km(start[0], start[1], points[route[0]][0], points[route[0]][1])
    for a, b in zip(route, route[1:]):
        total += _haversine_km(points[a][0], points[a][1], points[b][0], points[b][1])
    if end is not None:
        total += _haversine_km(points[route[-1]][0], points[route[-1]][1], end[0], end[1])
    return total


def _two_opt(
    route: list[int],
    points: list[tuple[float, float]],
    start: tuple[float, float],
    end: tuple[float, float] | None,
) -> list[int]:
    """Classic 2-opt: repeatedly reverse a sub-segment of the route whenever
    doing so strictly shortens the total, until a full pass finds nothing
    left to improve (or _MAX_TWO_OPT_PASSES is hit -- see module docstring).
    Every reversal considered here keeps the same set of indices, just in a
    different order, so this can never lose or duplicate a point.
    """
    n = len(route)
    if n < 2:
        return route

    best = list(route)
    best_length = _route_length(best, points, start, end)

    for _ in range(_MAX_TWO_OPT_PASSES):
        improved_this_pass = False
        for i in range(n - 1):
            for j in range(i + 1, n):
                candidate = best[:i] + list(reversed(best[i:j + 1])) + best[j + 1:]
                candidate_length = _route_length(candidate, points, start, end)
                if candidate_length < best_length - _MIN_IMPROVEMENT_KM:
                    best = candidate
                    best_length = candidate_length
                    improved_this_pass = True
        if not improved_this_pass:
            break  # no reversal in this pass helped -- a local optimum

    return best


# --------------------------------------------------------------------------
# shared distance helper
# --------------------------------------------------------------------------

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
