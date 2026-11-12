"""The automatic route import: a footpath from a trailhead to its spot, from
the walkable OpenStreetMap ways around them.

Admin-time only. The result is a preview the admin checks on a map before
saving, because a mapped path can be closed in reality or the network can
have a gap; when no path is found this says why in plain English instead of
guessing, and the admin falls back to GPX, a paste or a drawing.
"""

from __future__ import annotations

import heapq
import itertools
import math
import time
from dataclasses import dataclass, field

from trails.geometry import haversine_m

# Documented copy of itinerary/osm_venues.py's OVERPASS_URLS, keep in sync by
# hand (test_osm_path pins the two lists equal): the import should use the
# same fair-use mirrors as the planner, and trails/ does not import from
# itinerary/ (doctrine rule 1).
OVERPASS_URLS = [
    "https://overpass-api.de/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
    "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
]

WALKABLE = {"footway", "path", "track", "steps", "bridleway", "pedestrian",
            "living_street", "residential", "service", "unclassified"}

# Ways that exist for walking. The rest of WALKABLE are minor roads: legal
# and often the only link, but a traveller would rather be on the path, so
# each road metre costs 1.3 path metres in the search.
_FOOTPATHS = {"footway", "path", "track", "steps", "bridleway", "pedestrian"}
_ROAD_WEIGHT = 1.3

# OSM's access rule for a walker: foot= is the specific tag and wins over
# the general access= in both directions, so a private estate track signed
# foot=permissive is open, and an access=yes way tagged foot=private is not.
_FOOT_ALLOWED = {"yes", "designated", "permissive"}
_FOOT_BARRED = {"no", "private"}
_ACCESS_BARRED = {"no", "private"}

# sac_scale, easiest first. Everything from demanding_mountain_hiking up is
# scrambling or worse.
_SAC_ROUGH = {"mountain_hiking"}
_SAC_VERY_ROUGH = {"demanding_mountain_hiking", "alpine_hiking",
                   "demanding_alpine_hiking", "difficult_alpine_hiking"}
# Loose or soft ground slows a walk on a path or track. On a footway or a
# road the same tag usually means a park's gravel walk, not a rough one.
_ROUGH_SURFACES = {"rock", "scree", "gravel", "ground", "mud"}

# Overpass's own budget, and the client's a little above it so a slow
# answer is not cut off just before it lands.
_OVERPASS_QUERY_TIMEOUT_S = 15
_OVERPASS_HTTP_TIMEOUT_S = 20
# All mirrors together. The preview's height lookup can take 30 s more
# (trails/elevation.py: three 10 s calls), and a fronting proxy gives up on
# a request near 100 s, so three mirrors at 20 s plus that (90 s) cut it too
# fine: the admin saw a gateway error instead of a reason. 40 + 30 leaves
# room.
_OVERPASS_BUDGET_S = 40

_M_PER_DEG_LAT = 111_320.0

# Snapping picks the nearest graph node, but OSM puts nodes only where a
# way bends: a straight footway can run 300 m between two, so a spot 40 m
# beside its middle read as "more than 150 m from any footpath". Segments
# longer than this get virtual nodes every <= 25 m, which makes the nearest
# node the nearest point on the path to within about 12 m.
DENSIFY_M = 25.0

# Off-path metres (trailhead or spot to the node the walk joins at) cost
# more than path metres. At 1x the search would cut a straight line across
# up to 150 m of open ground to a node further along and skip the path.
# At weight w the cheapest join sits h / sqrt(w*w - 1) along from the
# nearest point for an offset h: about a third of it at 3x.
_OFF_PATH_WEIGHT = 3.0


def build_query(a, b, pad_m: float = 600) -> str:
    """Every walkable way in a box around both ends, padded so a path that
    swings out around a hill is still inside it."""
    d_lat = pad_m / _M_PER_DEG_LAT
    mid_lat = math.radians((a[0] + b[0]) / 2)
    d_lon = pad_m / (_M_PER_DEG_LAT * max(math.cos(mid_lat), 0.01))
    south = min(a[0], b[0]) - d_lat
    north = max(a[0], b[0]) + d_lat
    west = min(a[1], b[1]) - d_lon
    east = max(a[1], b[1]) + d_lon
    kinds = "|".join(sorted(WALKABLE))
    return (
        f"[out:json][timeout:{_OVERPASS_QUERY_TIMEOUT_S}];"
        # Only foot=no is safe to drop server-side: an access=private way
        # can carry foot=yes, so access is judged in _walkable.
        f'way["highway"~"^({kinds})$"]["foot"!="no"]'
        f"({south:.6f},{west:.6f},{north:.6f},{east:.6f});"
        "out body;>;out skel qt;"
    )


def segment_terrain(tags) -> str:
    sac = tags.get("sac_scale")
    if sac in _SAC_VERY_ROUGH:
        return "very_rough"
    highway = tags.get("highway")
    if sac in _SAC_ROUGH or highway == "steps":
        return "rough"
    if highway in ("path", "track") and tags.get("surface") in _ROUGH_SURFACES:
        return "rough"
    return "normal"


def _walkable(tags) -> bool:
    # The query already drops foot=no, but a mirror's answer is not trusted
    # to have applied the filter, so the whole rule is applied here.
    if tags.get("highway") not in WALKABLE:
        return False
    foot = tags.get("foot")
    if foot in _FOOT_ALLOWED:
        return True
    if foot in _FOOT_BARRED:
        return False
    return tags.get("access") not in _ACCESS_BARRED


def _coord(element):
    lat, lon = element.get("lat"), element.get("lon")
    if not all(isinstance(v, (int, float)) and not isinstance(v, bool)
               and math.isfinite(v) for v in (lat, lon)):
        return None
    if not (-90 <= lat <= 90 and -180 <= lon <= 180):
        return None
    return (float(lat), float(lon))


def _is_virtual(nid) -> bool:
    # OSM ids are JSON numbers; a virtual node is a `(u, v, i)` tuple, the
    # i-th point between u and v, so the two can never collide.
    return isinstance(nid, tuple)


def _densify(nodes, u, v, every_m):
    """The ids from u to v with virtual nodes added so no step is longer
    than `every_m`. Interpolated in degrees: a step is 25 m, far too short
    for the curve of the earth to matter."""
    if not every_m:
        return [u, v]
    pieces = math.ceil(haversine_m(nodes[u], nodes[v]) / every_m)
    if pieces <= 1:
        return [u, v]
    (lat_u, lon_u), (lat_v, lon_v) = nodes[u], nodes[v]
    chain = [u]
    for i in range(1, pieces):
        t = i / pieces
        nid = (u, v, i)
        nodes[nid] = (lat_u + (lat_v - lat_u) * t, lon_u + (lon_v - lon_u) * t)
        chain.append(nid)
    chain.append(v)
    return chain


def parse_graph(osm_json, densify_m: float | None = DENSIFY_M):
    """Nodes `{id: (lat, lon)}` and a two-way adjacency list
    `{id: [(other_id, cost, terrain), ...]}` from an Overpass answer, long
    segments split by virtual nodes (`densify_m=None` leaves them whole).

    Each element is checked on its own: one malformed row costs that row,
    never the graph, and nothing here raises on a bad body.
    """
    nodes: dict = {}
    edges: dict = {}
    if not isinstance(osm_json, dict):
        return nodes, edges
    elements = osm_json.get("elements")
    if not isinstance(elements, list):
        return nodes, edges

    ways = []
    for el in elements:
        if not isinstance(el, dict):
            continue
        if el.get("type") == "node":
            c = _coord(el)
            if c is not None:
                nodes[el.get("id")] = c
        elif el.get("type") == "way":
            ways.append(el)

    for way in ways:
        tags = way.get("tags")
        refs = way.get("nodes")
        if not isinstance(tags, dict) or not isinstance(refs, list):
            continue
        if not _walkable(tags):
            continue
        weight = 1.0 if tags.get("highway") in _FOOTPATHS else _ROAD_WEIGHT
        terrain = segment_terrain(tags)
        for u, v in zip(refs, refs[1:]):
            # A node Overpass did not return (cut by the box) breaks only
            # the segments that touch it.
            if u == v or u not in nodes or v not in nodes:
                continue
            chain = _densify(nodes, u, v, densify_m)
            for p, q in zip(chain, chain[1:]):
                cost = haversine_m(nodes[p], nodes[q]) * weight
                edges.setdefault(p, []).append((q, cost, terrain))
                edges.setdefault(q, []).append((p, cost, terrain))
    return nodes, edges


# A straight line longer than this is a typo'd coordinate or a different
# walk: the box would hold every path for miles and time out on every mirror.
MAX_SPAN_M = 15_000

UNREACHABLE_REASON = (
    "OpenStreetMap could not be reached. Try again, or use GPX, paste or draw.")
_ORDER = ("very_rough", "rough")
_TERRAIN_MIN_STRETCH_M = 100.0


@dataclass
class PathResult:
    """`points` run trailhead -> mapped nodes -> spot, as `(lat, lon)`.
    On failure `points` is empty, `terrain` None and `reason` says why."""
    points: list = field(default_factory=list)
    terrain: str | None = None
    reason: str | None = None


def _within(nodes, edges, point, snap_m):
    """`{node: metres}` for every network node within `snap_m` of point.
    All of them, not the nearest: the nearest can be a stub joined to
    nothing while a connected path runs a few metres further away."""
    near = {}
    for nid in edges:
        d = haversine_m(point, nodes[nid])
        if d <= snap_m:
            near[nid] = d
    return near


def _route_terrain(metres_by_terrain) -> str:
    # The roughest class with more than 100 m of it: a short flight of steps
    # in a park does not make the whole walk rough.
    for terrain in _ORDER:
        if metres_by_terrain.get(terrain, 0.0) > _TERRAIN_MIN_STRETCH_M:
            return terrain
    return "normal"


def find_path(osm_json, start, end, snap_m: float = 150) -> PathResult:
    """The cheapest walk (Dijkstra) from any network node within `snap_m`
    of the trailhead to any within `snap_m` of the spot, the off-path legs
    at each end counted in, or a named reason when there is none."""
    nodes, edges = parse_graph(osm_json)
    start, end = (start[0], start[1]), (end[0], end[1])

    sources = _within(nodes, edges, start, snap_m)
    if not sources:
        return PathResult(
            reason=f"The trailhead is more than {snap_m:g} m from any mapped footpath")
    targets = _within(nodes, edges, end, snap_m)
    if not targets:
        return PathResult(
            reason=f"The spot is more than {snap_m:g} m from any mapped footpath")

    # The counter breaks cost ties: an OSM id and a virtual tuple id do not
    # compare.
    seq = itertools.count()
    best: dict = {}
    heap = []
    for nid, d in sources.items():
        best[nid] = d * _OFF_PATH_WEIGHT
        heap.append((best[nid], next(seq), nid))
    heapq.heapify(heap)
    prev: dict = {}
    goal, goal_cost = None, math.inf
    while heap:
        cost, _n, u = heapq.heappop(heap)
        # Every node still queued costs at least this much before its own
        # off-path leg, so none of them can finish cheaper.
        if cost >= goal_cost:
            break
        if cost > best[u]:
            continue
        if u in targets:
            total = cost + targets[u] * _OFF_PATH_WEIGHT
            if total < goal_cost:
                goal, goal_cost = u, total
        for v, step, terrain in edges[u]:
            c = cost + step
            if c < best.get(v, math.inf):
                best[v] = c
                prev[v] = (u, terrain)
                heapq.heappush(heap, (c, next(seq), v))
    if goal is None:
        return PathResult(reason="No mapped footpath connects the trailhead to the spot")

    # A seed nothing improved on has no prev: that is where the walk joined.
    chain = [goal]
    metres: dict = {}
    while chain[-1] in prev:
        u, terrain = prev[chain[-1]]
        # Metres, not cost: a road's 1.3x is a preference, not distance.
        metres[terrain] = metres.get(terrain, 0.0) + haversine_m(
            nodes[u], nodes[chain[-1]])
        chain.append(u)
    chain.reverse()
    # Interior virtual nodes lie on straight OSM segments and add nothing to
    # the line; the first and last stay, because they are where it joins.
    last = len(chain) - 1
    kept = [nodes[n] for i, n in enumerate(chain)
            if i in (0, last) or not _is_virtual(n)]
    return PathResult(points=[start] + kept + [end],
                      terrain=_route_terrain(metres))


def _usable(body) -> bool:
    if not isinstance(body, dict) or not isinstance(body.get("elements"), list):
        return False
    # Overpass reports its own timeouts and memory limits as a 200 with a
    # remark and whatever partial elements it had. A partial network can
    # invent a "no footpath connects" answer, so it counts as a failure.
    remark = body.get("remark")
    return not (isinstance(remark, str) and "error" in remark.lower())


def fetch_osm(a, b, http_get, clock=time.monotonic) -> dict | None:
    """The first mirror's usable answer, or None when every mirror failed or
    the budget ran out. Each call's timeout is capped by what is left of it."""
    query = build_query(a, b)
    started = clock()
    for url in OVERPASS_URLS:
        remaining = _OVERPASS_BUDGET_S - (clock() - started)
        if not (remaining > 0):
            break
        try:
            body = http_get(url, data={"data": query},
                            timeout=min(_OVERPASS_HTTP_TIMEOUT_S, remaining))
        except Exception:
            # Timeout, 504, rate limit, whatever the caller's transport
            # raises: try the next mirror, as the planner does.
            continue
        if _usable(body):
            return body
    return None


def osm_route(a, b, http_get) -> PathResult:
    if haversine_m(a, b) > MAX_SPAN_M:
        return PathResult(reason=(
            f"The trailhead is more than {MAX_SPAN_M // 1000} km from the spot. "
            "Check its coordinates, or use GPX, paste or draw."))
    body = fetch_osm(a, b, http_get)
    if body is None:
        return PathResult(reason=UNREACHABLE_REASON)
    return find_path(body, a, b)
