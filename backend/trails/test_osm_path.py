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
    build_query,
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

def test_edges_run_both_ways():
    nodes, edges = parse_graph(fixture())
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
    _nodes, edges = parse_graph(fixture())
    by_pair = {(2, other): terrain for other, _c, terrain in edges[2]}
    assert by_pair[(2, 4)] == "rough"
    assert by_pair[(2, 1)] == "normal"


def test_roads_cost_more_per_metre_than_footpaths():
    from trails.geometry import haversine_m
    _nodes, edges = parse_graph(fixture())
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
    _nodes, edges = parse_graph(_osm(nodes, [(12, [1, 3, 4, 5], {"highway": "service"})]))
    assert _neighbours(edges, 4) == {5}
    assert 1 not in edges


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

def test_query_boxes_both_ends_with_padding_and_filters_access():
    a, b = (55.9500, -3.1900), (55.9520, -3.1860)
    q = build_query(a, b, pad_m=600)
    assert q.startswith("[out:json]")
    for kind in WALKABLE:
        assert kind in q
    assert '["foot"!="no"]' in q and '["access"!="private"]' in q
    assert q.endswith("out body;>;out skel qt;")
    bbox = q[q.index('"private"]') + len('"private"]('):].split(")")[0]
    south, west, north, east = (float(x) for x in bbox.split(","))
    # 600 m is about 0.0054 degrees of latitude.
    assert south == pytest.approx(55.9500 - 0.0054, abs=0.0002)
    assert north == pytest.approx(55.9520 + 0.0054, abs=0.0002)
    assert west < -3.1900 - 0.009 and east > -3.1860 + 0.009


def test_mirrors_match_the_planner():
    from itinerary.osm_venues import OVERPASS_URLS as planner
    assert OVERPASS_URLS == planner
