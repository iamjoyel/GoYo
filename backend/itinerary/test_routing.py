"""Spec for itinerary/routing.py -- day clustering and route ordering (Task C6, RED).

This module does not implement anything; it is the executable spec that
itinerary/routing.py must satisfy. It is written and run BEFORE routing.py
exists, so collecting it currently fails on import -- that failure is the
expected "RED" state of this task.

--------------------------------------------------------------------------
Spec: itinerary/routing.py must expose

    cluster_points(points, k) -> list[list[int]]
        Group point INDICES into at most `k` geographic clusters. Pure,
        coordinate-only (no Candidate, no requirements, no I/O), and
        deterministic for a given input.

    order_route(points, start, end=None, fixed=None) -> list[int]
        Return the visiting order of point indices for one day: a
        nearest-neighbour seed from `start`, improved by 2-opt until no
        improving swap remains. If `end` is given the route should finish
        nearest it; `end` itself never appears in the returned indices.
        `fixed` is accepted but has no effect -- this function orders, it
        never drops.

These tests assert PROPERTIES (every index appears exactly once, 2-opt
never lengthens the nearest-neighbour seed, degenerate inputs never
raise, results are deterministic) rather than one hard-coded expected
order, because many orders tie and a brittle expectation would break on
any future tuning of the search.

No test in this file touches the network, main.py, or any third-party
package -- see itinerary/types.py's module docstring for why the whole
package holds to that rule. This file keeps its own tiny local haversine
(duplicated on purpose, matching e.g. itinerary/filtering.py) purely to
compute reference lengths for the assertions below; it is never imported
from routing.py.
--------------------------------------------------------------------------
"""

from __future__ import annotations

import itertools
import math

import pytest

# This import is the RED failure: itinerary/routing.py does not exist yet.
from itinerary.routing import cluster_points, order_route


# --------------------------------------------------------------------------
# local, test-only helpers -- independent of routing.py's internals, so
# these tests exercise the public contract, not the implementation.
# --------------------------------------------------------------------------

def _haversine_km(lat1, lon1, lat2, lon2):
    earth_radius_km = 6371.0
    dlat = math.radians(lat2 - lat1)
    dlon = math.radians(lon2 - lon1)
    a = (
        math.sin(dlat / 2) ** 2
        + math.cos(math.radians(lat1)) * math.cos(math.radians(lat2)) * math.sin(dlon / 2) ** 2
    )
    c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a))
    return earth_radius_km * c


def _order_length(order, points, start, end=None):
    """Total start -> points[order[0]] -> ... -> (end, if given) distance."""
    if not order:
        return 0.0
    total = _haversine_km(start[0], start[1], points[order[0]][0], points[order[0]][1])
    for a, b in zip(order, order[1:]):
        total += _haversine_km(points[a][0], points[a][1], points[b][0], points[b][1])
    if end is not None:
        total += _haversine_km(points[order[-1]][0], points[order[-1]][1], end[0], end[1])
    return total


def _greedy_only_order(points, start):
    """A plain nearest-neighbour walk with NO 2-opt improvement -- the
    "old engine" style baseline these tests check order_route beats.
    Deliberately reimplemented here (not imported from routing.py) so the
    comparison is against an independent reference, not routing.py's own
    seed function.
    """
    remaining = list(range(len(points)))
    order = []
    current = start
    while remaining:
        nearest = min(
            remaining,
            key=lambda i: _haversine_km(current[0], current[1], points[i][0], points[i][1]),
        )
        order.append(nearest)
        remaining.remove(nearest)
        current = points[nearest]
    return order


# --------------------------------------------------------------------------
# cluster_points -- every index appears exactly once
# --------------------------------------------------------------------------

@pytest.mark.parametrize("points,k", [
    ([(0.0, 0.0), (0.1, 0.1), (5.0, 5.0), (5.1, 5.1), (10.0, 0.0)], 2),
    ([(0.0, 0.0)], 3),
    ([(1.0, 1.0), (1.0, 1.0), (1.0, 1.0)], 2),
    ([(float(i), float(i)) for i in range(7)], 3),
    ([(0.0, 0.0), (1.0, 1.0), (2.0, 2.0)], 3),
])
def test_cluster_points_every_index_appears_exactly_once(points, k):
    clusters = cluster_points(points, k)

    flat = [i for cluster in clusters for i in cluster]
    assert sorted(flat) == list(range(len(points)))


# --------------------------------------------------------------------------
# cluster_points -- separates tight, far-apart groups
# --------------------------------------------------------------------------

def test_cluster_points_separates_two_tight_far_apart_groups():
    # Group A: three points within ~0.02 degrees of each other.
    group_a = [(0.0, 0.0), (0.01, 0.01), (0.02, 0.0)]
    # Group B: three points within ~0.02 degrees of each other, but the
    # whole group is ~1500 km away from group A.
    group_b = [(10.0, 10.0), (10.01, 10.01), (10.02, 10.0)]
    points = group_a + group_b

    clusters = cluster_points(points, 2)

    assert len(clusters) == 2
    cluster_sets = [set(c) for c in clusters]
    assert {0, 1, 2} in cluster_sets
    assert {3, 4, 5} in cluster_sets


# --------------------------------------------------------------------------
# cluster_points -- determinism
# --------------------------------------------------------------------------

def test_cluster_points_is_deterministic():
    points = [(0.0, 0.0), (0.01, 0.02), (5.0, 5.0), (5.02, 5.01), (9.0, -3.0), (9.01, -3.02)]

    first = cluster_points(points, 3)
    second = cluster_points(points, 3)

    assert first == second


# --------------------------------------------------------------------------
# cluster_points -- degenerate inputs never raise
# --------------------------------------------------------------------------

@pytest.mark.parametrize("points,k", [
    ([], 3),
    ([(1.0, 1.0)], 1),
    ([(1.0, 1.0)], 0),
    ([(1.0, 1.0)] * 4, 2),      # identical points
    ([(1.0, 1.0), (2.0, 2.0)], 0),
    ([(1.0, 1.0), (2.0, 2.0)], -5),
    ([(1.0, 1.0), (2.0, 2.0)], 10),  # k > len(points)
])
def test_cluster_points_degenerate_inputs_do_not_raise(points, k):
    result = cluster_points(points, k)

    flat = [i for cluster in result for i in cluster]
    assert sorted(flat) == list(range(len(points)))
    assert all(cluster for cluster in result)  # no empty clusters padded in


# --------------------------------------------------------------------------
# order_route -- every index appears exactly once
# --------------------------------------------------------------------------

@pytest.mark.parametrize("points", [
    [],
    [(1.0, 1.0)],
    [(0.0, 0.0), (0.0, 1.0), (1.0, 0.0), (1.0, 1.0)],
    [(2.0, 2.0)] * 5,  # identical points
    [(0.2, 0.1), (0.3, -0.2), (0.5, 0.3), (0.1, 0.5), (0.4, 0.4), (0.0, 0.3)],
])
def test_order_route_every_index_appears_exactly_once(points):
    start = (0.0, 0.0)

    order = order_route(points, start)

    assert sorted(order) == list(range(len(points)))


def test_order_route_every_index_appears_exactly_once_with_end_and_fixed():
    points = [(0.2, 0.1), (0.3, -0.2), (0.5, 0.3), (0.1, 0.5)]
    start = (0.0, 0.0)
    end = (0.6, 0.6)

    order = order_route(points, start, end=end, fixed={1, 3})

    assert sorted(order) == [0, 1, 2, 3]


# --------------------------------------------------------------------------
# order_route -- 2-opt never lengthens the nearest-neighbour seed, and
# strictly shortens it on a case built so the greedy walk is suboptimal.
# --------------------------------------------------------------------------

# Constructed by hand and confirmed against the nearest-neighbour rule:
# from `start`, the nearest point is index 0, then 1, then 2, then 3 --
# i.e. plain greedy visits them in index order. But reversing just the
# middle two (index 0 and 1) into start -> 1 -> 0 -> 2 -> 3 is strictly
# shorter, because point 1 sits almost as close to `start` as point 0
# does while point 0 sits much closer to point 2 than point 1 does. 2-opt
# must find at least that one reversal, so order_route's result can never
# be as long as the plain greedy walk here.
_SUBOPTIMAL_GREEDY_START = (0.0, 0.0)
_SUBOPTIMAL_GREEDY_POINTS = [
    (0.2, 0.1),    # index 0
    (0.3, -0.2),   # index 1
    (0.5, 0.3),    # index 2
    (0.1, 0.5),    # index 3
]


def test_greedy_walk_on_the_constructed_case_visits_points_in_index_order():
    # Sanity-checks the docstring's claim about this fixture, independent
    # of order_route -- if this ever stops holding the fixture no longer
    # demonstrates what the test below needs it to demonstrate.
    greedy_order = _greedy_only_order(_SUBOPTIMAL_GREEDY_POINTS, _SUBOPTIMAL_GREEDY_START)

    assert greedy_order == [0, 1, 2, 3]


def test_two_opt_strictly_shortens_a_provably_suboptimal_greedy_walk():
    greedy_order = _greedy_only_order(_SUBOPTIMAL_GREEDY_POINTS, _SUBOPTIMAL_GREEDY_START)
    greedy_length = _order_length(greedy_order, _SUBOPTIMAL_GREEDY_POINTS, _SUBOPTIMAL_GREEDY_START)

    improved_order = order_route(_SUBOPTIMAL_GREEDY_POINTS, _SUBOPTIMAL_GREEDY_START)
    improved_length = _order_length(improved_order, _SUBOPTIMAL_GREEDY_POINTS, _SUBOPTIMAL_GREEDY_START)

    assert sorted(improved_order) == [0, 1, 2, 3]
    assert improved_length < greedy_length


@pytest.mark.parametrize("points", [
    [(0.1, 0.0), (0.2, 0.05), (0.05, 0.2)],
    [(0.2, 0.1), (0.3, -0.2), (0.5, 0.3), (0.1, 0.5)],
    [(1.0, 1.0), (1.0, 1.0), (2.0, 2.0)],
    [(0.4, 0.1), (0.1, 0.4), (0.4, 0.4), (0.1, 0.1), (0.25, 0.25)],
])
def test_two_opt_never_makes_the_route_longer_than_the_greedy_seed(points):
    start = (0.0, 0.0)

    greedy_order = _greedy_only_order(points, start)
    greedy_length = _order_length(greedy_order, points, start)

    result = order_route(points, start)
    result_length = _order_length(result, points, start)

    assert result_length <= greedy_length + 1e-9


# --------------------------------------------------------------------------
# order_route -- with `end` given, the route actually ends nearest it
# (checked by exhaustively enumerating every alternative order).
# --------------------------------------------------------------------------

def test_route_with_end_matches_the_best_of_every_exhaustively_enumerated_order():
    start = (0.0, 0.0)
    end = (0.05, 0.6)
    points = [
        (0.2, 0.1),
        (0.3, -0.2),
        (0.1, 0.5),
        (0.15, 0.55),
    ]

    best_length = min(
        _order_length(list(perm), points, start, end)
        for perm in itertools.permutations(range(len(points)))
    )

    result = order_route(points, start, end=end)
    result_length = _order_length(result, points, start, end)

    assert sorted(result) == list(range(len(points)))
    assert result_length == pytest.approx(best_length, rel=1e-9)


def test_route_with_end_none_is_open_ended_and_still_covers_every_point():
    start = (0.0, 0.0)
    points = [(0.2, 0.1), (0.3, -0.2), (0.5, 0.3)]

    result = order_route(points, start, end=None)

    assert sorted(result) == [0, 1, 2]


# --------------------------------------------------------------------------
# order_route -- determinism
# --------------------------------------------------------------------------

def test_order_route_is_deterministic():
    points = [(0.2, 0.1), (0.3, -0.2), (0.5, 0.3), (0.1, 0.5), (0.4, 0.4)]
    start = (0.0, 0.0)

    first = order_route(points, start)
    second = order_route(points, start)

    assert first == second


def test_order_route_is_deterministic_with_end():
    points = [(0.2, 0.1), (0.3, -0.2), (0.5, 0.3), (0.1, 0.5)]
    start = (0.0, 0.0)
    end = (0.6, 0.6)

    first = order_route(points, start, end=end)
    second = order_route(points, start, end=end)

    assert first == second


# --------------------------------------------------------------------------
# order_route -- fixed is accepted but never drops or otherwise changes
# the result; this function only ever orders, it never drops.
# --------------------------------------------------------------------------

def test_fixed_indices_are_never_dropped_and_do_not_change_the_result():
    points = [(0.0, 1.0), (0.0, 2.0), (0.0, 3.0)]
    start = (0.0, 0.0)

    without_fixed = order_route(points, start)
    with_fixed = order_route(points, start, fixed={0, 2})

    assert sorted(with_fixed) == [0, 1, 2]
    assert with_fixed == without_fixed


# --------------------------------------------------------------------------
# order_route -- degenerate inputs never raise
# --------------------------------------------------------------------------

@pytest.mark.parametrize("points", [
    [],
    [(1.0, 1.0)],
    [(2.0, 2.0)] * 4,  # identical points
])
def test_order_route_degenerate_inputs_do_not_raise(points):
    start = (0.0, 0.0)

    result = order_route(points, start)

    assert sorted(result) == list(range(len(points)))


def test_order_route_degenerate_inputs_do_not_raise_with_end():
    result = order_route([], (0.0, 0.0), end=(1.0, 1.0))
    assert result == []

    result_single = order_route([(1.0, 1.0)], (0.0, 0.0), end=(2.0, 2.0))
    assert result_single == [0]
