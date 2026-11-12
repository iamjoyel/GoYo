"""Finding a footpath from a trailhead to its spot in OpenStreetMap.

The fixture is a small hand-drawn network north of a trailhead:

    n4 ---- n5 ---- n6      way 13: a path tagged foot=no (excluded)
    |    .
  steps    . road
    |        n3            way 12: residential 1-3-4, about 334 m
    n2      .
    |     .                way 10: footway 1-2, about 111 m
    n1                     way 11: steps 2-4, about 111 m

so the footway-and-steps line (222 m) beats the road (334 m at 1.3x).
"""

import pytest

from trails.osm_path import (
    OVERPASS_URLS,
    WALKABLE,
    PathResult,
    build_query,
    fetch_osm,
    find_path,
    osm_route,
    parse_graph,
    segment_terrain,
)

N = {
    1: (55.9500, -3.1900),
    2: (55.9510, -3.1900),
    3: (55.9510, -3.1880),
    4: (55.9520, -3.1900),
    5: (55.9520, -3.1880),
    6: (55.9520, -3.1860),
}


def _osm(nodes, ways):
    elements = [{"type": "way", "id": wid, "nodes": refs, "tags": tags}
                for wid, refs, tags in ways]
    elements += [{"type": "node", "id": nid, "lat": lat, "lon": lon}
                 for nid, (lat, lon) in nodes.items()]
    return {"version": 0.6, "elements": elements}


BASE_WAYS = [
    (10, [1, 2], {"highway": "footway"}),
    (11, [2, 4], {"highway": "steps"}),
    (12, [1, 3, 4], {"highway": "residential"}),
    (13, [4, 5, 6], {"highway": "path", "foot": "no"}),
]


def fixture():
    return _osm(N, BASE_WAYS)


def _neighbours(edges, nid):
    return {other for other, _cost, _terrain in edges.get(nid, [])}


# ---- the graph ----------------------------------------------------------

# The structure tests read the graph undensified, so a neighbour is still
# the next OSM node; densification has tests of its own below.

def test_edges_run_both_ways():
    nodes, edges = parse_graph(fixture(), densify_m=None)
    assert 2 in _neighbours(edges, 1) and 1 in _neighbours(edges, 2)
    assert 4 in _neighbours(edges, 2) and 2 in _neighbours(edges, 4)
    assert nodes[1] == N[1]


def test_a_foot_no_way_is_left_out():
    _nodes, edges = parse_graph(fixture())
    assert 5 not in _neighbours(edges, 4)
    assert 5 not in edges and 6 not in edges


def test_a_private_or_unwalkable_way_is_left_out():
    osm = _osm(N, [(20, [1, 2], {"highway": "footway", "access": "private"}),
                   (21, [2, 4], {"highway": "primary"}),
                   (22, [4, 5], {"foot": "yes"})])
    _nodes, edges = parse_graph(osm)
    assert edges == {}


def test_a_steps_way_is_rough():
    _nodes, edges = parse_graph(fixture(), densify_m=None)
    by_pair = {(2, other): terrain for other, _c, terrain in edges[2]}
    assert by_pair[(2, 4)] == "rough"
    assert by_pair[(2, 1)] == "normal"


def test_roads_cost_more_per_metre_than_footpaths():
    from trails.geometry import haversine_m
    _nodes, edges = parse_graph(fixture(), densify_m=None)
    footway = {o: c for o, c, _t in edges[1]}[2]
    road = {o: c for o, c, _t in edges[1]}[3]
    assert footway == pytest.approx(haversine_m(N[1], N[2]))
    assert road == pytest.approx(haversine_m(N[1], N[3]) * 1.3)


@pytest.mark.parametrize("body", [None, [], {"elements": "x"}, {}, {
    "elements": [{"type": "way", "id": 1, "nodes": "1,2",
                  "tags": {"highway": "path"}},
                 {"type": "node", "id": 2, "lat": "north", "lon": 1.0},
                 "garbage"]}])
def test_a_malformed_answer_is_an_empty_graph(body):
    assert parse_graph(body) == ({}, {})


def test_a_way_through_a_missing_node_keeps_its_other_segments():
    nodes = {k: v for k, v in N.items() if k != 3}
    _nodes, edges = parse_graph(_osm(nodes, [(12, [1, 3, 4, 5], {"highway": "service"})]),
                                densify_m=None)
    assert _neighbours(edges, 4) == {5}
    assert 1 not in edges


def test_a_long_segment_is_split_into_short_virtual_steps():
    from trails.geometry import haversine_m
    nodes, edges = parse_graph(fixture())   # 1-2 is about 111 m
    virtual = [n for n in _neighbours(edges, 1) if not isinstance(n, int)]
    assert len(virtual) == 2   # one on the footway to 2, one on the road to 3
    for n in virtual:
        assert haversine_m(nodes[1], nodes[n]) <= 25.0
    # Walking the footway's virtual chain costs what the segment did.
    at, total, seen = 1, 0.0, {1}
    while at != 2:
        nxt, cost = next((o, c) for o, c, _t in edges[at]
                         if o not in seen and (o == 2 or (
                             isinstance(o, tuple) and o[:2] in ((1, 2), (2, 1)))))
        total, at = total + cost, nxt
        seen.add(nxt)
    assert total == pytest.approx(haversine_m(N[1], N[2]))


def test_virtual_ids_never_collide_with_osm_ids():
    nodes, _edges = parse_graph(fixture())
    osm_ids = set(N)
    extra = set(nodes) - osm_ids
    assert extra and not any(isinstance(n, int) for n in extra)


@pytest.mark.parametrize("extra, walkable", [
    ({}, True),
    ({"access": "no"}, False),
    ({"access": "private"}, False),
    ({"access": "destination"}, True),
    # foot= is the walker's own tag, so it overrides access= either way.
    ({"access": "no", "foot": "yes"}, True),
    ({"access": "private", "foot": "designated"}, True),
    ({"access": "no", "foot": "permissive"}, True),
    ({"foot": "no"}, False),
    ({"foot": "private"}, False),
    ({"access": "yes", "foot": "private"}, False),
    ({"foot": "use_sidepath"}, True),
])
def test_access_tags_decide_who_may_walk_a_way(extra, walkable):
    _nodes, edges = parse_graph(_osm(N, [(50, [1, 2], {"highway": "track", **extra})]))
    assert bool(edges) is walkable


# ---- terrain ------------------------------------------------------------

@pytest.mark.parametrize("tags, terrain", [
    ({"highway": "path"}, "normal"),
    ({"highway": "path", "sac_scale": "hiking"}, "normal"),
    ({"highway": "path", "sac_scale": "mountain_hiking"}, "rough"),
    ({"highway": "path", "sac_scale": "demanding_mountain_hiking"}, "very_rough"),
    ({"highway": "path", "sac_scale": "alpine_hiking"}, "very_rough"),
    ({"highway": "path", "sac_scale": "difficult_alpine_hiking"}, "very_rough"),
    ({"highway": "steps"}, "rough"),
    ({"highway": "path", "surface": "scree"}, "rough"),
    ({"highway": "track", "surface": "gravel"}, "rough"),
    ({"highway": "track", "surface": "mud"}, "rough"),
    # A gravel footway in a park is not a rough walk.
    ({"highway": "footway", "surface": "gravel"}, "normal"),
    ({"highway": "residential", "surface": "ground"}, "normal"),
    ({"highway": "path", "sac_scale": "made_up"}, "normal"),
])
def test_segment_terrain(tags, terrain):
    assert segment_terrain(tags) == terrain


# ---- the query ----------------------------------------------------------

def test_query_boxes_both_ends_with_padding_and_filters_foot_no():
    a, b = (55.9500, -3.1900), (55.9520, -3.1860)
    q = build_query(a, b, pad_m=600)
    assert q.startswith("[out:json]")
    for kind in WALKABLE:
        assert kind in q
    assert '["foot"!="no"]' in q
    # access=private with foot=yes is a walkable way: the query must not
    # drop it, so access is judged in parse_graph, not by Overpass.
    assert '"access"' not in q
    assert q.endswith("out body;>;out skel qt;")
    bbox = q[q.index('"no"]') + len('"no"]('):].split(")")[0]
    south, west, north, east = (float(x) for x in bbox.split(","))
    # 600 m is about 0.0054 degrees of latitude.
    assert south == pytest.approx(55.9500 - 0.0054, abs=0.0002)
    assert north == pytest.approx(55.9520 + 0.0054, abs=0.0002)
    assert west < -3.1900 - 0.009 and east > -3.1860 + 0.009


def test_mirrors_match_the_planner():
    from itinerary.osm_venues import OVERPASS_URLS as planner
    assert OVERPASS_URLS == planner


# ---- the shortest path ------------------------------------------------------

TRAILHEAD = (55.94995, -3.19005)   # a few metres off n1
SPOT = (55.95205, -3.19003)        # a few metres off n4


def test_the_path_takes_the_footway_not_the_longer_road():
    result = find_path(fixture(), TRAILHEAD, SPOT)
    assert isinstance(result, PathResult)
    assert result.reason is None
    assert result.points == [TRAILHEAD, N[1], N[2], N[4], SPOT]


def test_more_than_100_m_of_steps_makes_the_route_rough():
    assert find_path(fixture(), TRAILHEAD, SPOT).terrain == "rough"


def test_a_short_flight_of_steps_leaves_the_route_normal():
    nodes = dict(N)
    nodes[2] = (55.9515, -3.1900)  # steps 2-4 now about 56 m
    osm = _osm(nodes, BASE_WAYS)
    result = find_path(osm, TRAILHEAD, SPOT)
    assert result.points[1:-1] == [nodes[1], nodes[2], N[4]]
    assert result.terrain == "normal"


def test_the_road_is_taken_when_it_is_the_only_link():
    osm = _osm(N, [w for w in BASE_WAYS if w[0] == 12])
    result = find_path(osm, TRAILHEAD, SPOT)
    assert result.points[1:-1] == [N[1], N[3], N[4]]
    assert result.terrain == "normal"


def test_a_spot_on_a_separate_network_gets_the_connect_reason():
    nodes = dict(N)
    nodes[7] = (55.9600, -3.1900)
    nodes[8] = (55.9605, -3.1900)
    osm = _osm(nodes, BASE_WAYS + [(14, [7, 8], {"highway": "path"})])
    result = find_path(osm, TRAILHEAD, (55.96052, -3.19001))
    assert result.points == []
    assert result.terrain is None
    assert result.reason == "No mapped footpath connects the trailhead to the spot"


def test_a_far_trailhead_gets_the_snap_reason():
    result = find_path(fixture(), (55.9450, -3.1900), SPOT)  # ~550 m south
    assert result.points == []
    assert result.reason == "The trailhead is more than 150 m from any mapped footpath"


def test_a_far_spot_gets_the_snap_reason():
    # n6 is only on the foot=no way, so it is not in the network at all.
    result = find_path(fixture(), TRAILHEAD, N[6])
    assert result.reason == "The spot is more than 150 m from any mapped footpath"


# A straight footway whose two nodes are 300 m apart, running north.
_LONG = {
    30: (55.9600, -3.2000),
    31: (55.9627, -3.2000),
}
# 40 m east of its midpoint: about 155 m from either node.
_BESIDE_MIDDLE = (55.96135, -3.2000 + 40 / 62_340)


def test_a_spot_beside_the_middle_of_a_long_segment_routes():
    osm = _osm(_LONG, [(30, [30, 31], {"highway": "footway"})])
    trailhead = (55.95998, -3.20003)
    result = find_path(osm, trailhead, _BESIDE_MIDDLE)
    assert result.reason is None
    from trails.geometry import haversine_m
    assert result.points[0] == trailhead and result.points[-1] == _BESIDE_MIDDLE
    assert result.points[1] == _LONG[30]
    # It leaves the footway beside the spot, not at a node 155 m away.
    assert haversine_m(result.points[-2], _BESIDE_MIDDLE) < 50
    # Only the joining points survive: the interior virtual steps are on
    # the straight segment and add nothing to the line.
    assert len(result.points) == 4


def test_a_nearer_isolated_stub_does_not_hijack_the_route():
    nodes = dict(N)
    # A 17 m stub 6 m west of the trailhead, joined to nothing. n1 on the
    # real network is about 14 m away.
    nodes[40] = (55.94995, -3.19030)
    nodes[41] = (55.95010, -3.19030)
    trailhead = (55.94995, -3.19020)
    osm = _osm(nodes, BASE_WAYS + [(40, [40, 41], {"highway": "path"})])
    result = find_path(osm, trailhead, SPOT)
    assert result.reason is None
    assert result.points == [trailhead, N[1], N[2], N[4], SPOT]


def test_a_nearer_isolated_stub_by_the_spot_does_not_end_the_route_either():
    nodes = dict(N)
    nodes[42] = (55.95205, -3.19025)
    nodes[43] = (55.95220, -3.19025)
    osm = _osm(nodes, BASE_WAYS + [(41, [42, 43], {"highway": "path"})])
    spot = (55.95205, -3.19015)
    result = find_path(osm, TRAILHEAD, spot)
    assert result.reason is None
    assert result.points == [TRAILHEAD, N[1], N[2], N[4], spot]


def test_an_empty_answer_reads_as_no_footpath_near_the_trailhead():
    result = find_path({"elements": []}, TRAILHEAD, SPOT)
    assert result.reason == "The trailhead is more than 150 m from any mapped footpath"


# ---- fetching -------------------------------------------------------------------

class FakeOverpass:
    def __init__(self, answers):
        self.answers = list(answers)
        self.calls = []

    def __call__(self, url, *, params=None, data=None, timeout=None):
        self.calls.append((url, params, data, timeout))
        answer = self.answers.pop(0)
        if isinstance(answer, Exception):
            raise answer
        return answer


def test_mirrors_are_tried_in_order_until_one_answers():
    fake = FakeOverpass([None, fixture()])
    assert fetch_osm(TRAILHEAD, SPOT, fake) == fixture()
    assert [c[0] for c in fake.calls] == OVERPASS_URLS[:2]
    url, params, data, timeout = fake.calls[1]
    # Overpass takes the query as a POSTed form field, as the planner sends it.
    assert data == {"data": build_query(TRAILHEAD, SPOT)}
    assert timeout is not None


def test_an_exception_or_an_overpass_error_moves_on_to_the_next_mirror():
    timed_out = {"elements": [], "remark": "runtime error: Query timed out in \"query\""}
    fake = FakeOverpass([TimeoutError("504"), timed_out, fixture()])
    assert fetch_osm(TRAILHEAD, SPOT, fake) == fixture()
    assert len(fake.calls) == 3


def test_every_mirror_failing_is_none():
    fake = FakeOverpass([None, ConnectionError("down"), ["not", "a", "dict"]])
    assert fetch_osm(TRAILHEAD, SPOT, fake) is None


class FakeClock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now


class SlowOverpass(FakeOverpass):
    """Each answer takes `seconds` of the fake clock to arrive."""
    def __init__(self, clock, answers):
        super().__init__([a for a, _s in answers])
        self.clock = clock
        self.seconds = [sec for _a, sec in answers]

    def __call__(self, url, **kw):
        self.clock.now += self.seconds[len(self.calls)]
        return super().__call__(url, **kw)


def test_no_further_mirror_is_tried_once_the_budget_is_spent():
    # A fronting proxy gives up near 100 s, and the height lookup after this
    # can take 30 s more: the mirrors get 40 s between them.
    clock = FakeClock()
    fake = SlowOverpass(clock, [(TimeoutError("504"), 20), (None, 21), (fixture(), 1)])
    assert fetch_osm(TRAILHEAD, SPOT, fake, clock=clock) is None
    assert len(fake.calls) == 2


def test_a_later_mirror_gets_only_what_is_left_of_the_budget():
    clock = FakeClock()
    fake = SlowOverpass(clock, [(None, 20), (None, 12), (fixture(), 1)])
    assert fetch_osm(TRAILHEAD, SPOT, fake, clock=clock) == fixture()
    timeouts = [c[3] for c in fake.calls]
    assert timeouts[0] == 20
    assert timeouts[1] == 20
    assert timeouts[2] == pytest.approx(8)


def test_osm_route_finds_the_path():
    result = osm_route(TRAILHEAD, SPOT, FakeOverpass([fixture()]))
    assert result.reason is None
    assert result.points[0] == TRAILHEAD and result.points[-1] == SPOT


def test_osm_route_says_when_openstreetmap_is_unreachable():
    result = osm_route(TRAILHEAD, SPOT, FakeOverpass([None, None, None]))
    assert result.points == []
    assert result.reason == (
        "OpenStreetMap could not be reached. Try again, or use GPX, paste or draw.")


def test_osm_route_will_not_box_a_whole_region():
    # A typo'd trailhead 100 km off would ask Overpass for every path in
    # between and time out on every mirror. It is refused before any call.
    fake = FakeOverpass([])
    result = osm_route((55.0, -3.19), SPOT, fake)
    assert fake.calls == []
    assert result.points == []
    assert "15 km" in result.reason
