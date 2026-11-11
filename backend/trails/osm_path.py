"""The automatic route import: a footpath from a trailhead to its spot, from
the walkable OpenStreetMap ways around them.

Admin-time only. The result is a preview the admin checks on a map before
saving, because a mapped path can be closed in reality or the network can
have a gap; when no path is found this says why in plain English instead of
guessing, and the admin falls back to GPX, a paste or a drawing.
"""

from __future__ import annotations

import heapq
import math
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

# sac_scale, easiest first. Everything from demanding_mountain_hiking up is
# scrambling or worse.
_SAC_ROUGH = {"mountain_hiking"}
_SAC_VERY_ROUGH = {"demanding_mountain_hiking", "alpine_hiking",
                   "demanding_alpine_hiking", "difficult_alpine_hiking"}
# Loose or soft ground slows a walk on a path or track. On a footway or a
# road the same tag usually means a park's gravel walk, not a rough one.
_ROUGH_SURFACES = {"rock", "scree", "gravel", "ground", "mud"}

# Overpass's own budget, and the client's a little above it so a slow
# answer is not cut off just before it lands. Three mirrors at 20 s is the
# worst an admin preview can wait.
_OVERPASS_QUERY_TIMEOUT_S = 15
_OVERPASS_HTTP_TIMEOUT_S = 20

_M_PER_DEG_LAT = 111_320.0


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
        f'way["highway"~"^({kinds})$"]["foot"!="no"]["access"!="private"]'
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
    # The query already filters these, but a mirror's answer is not trusted
    # to have applied the filter.
    return (tags.get("highway") in WALKABLE and tags.get("foot") != "no"
            and tags.get("access") != "private")


def _coord(element):
    lat, lon = element.get("lat"), element.get("lon")
    if not all(isinstance(v, (int, float)) and not isinstance(v, bool)
               and math.isfinite(v) for v in (lat, lon)):
        return None
    if not (-90 <= lat <= 90 and -180 <= lon <= 180):
        return None
    return (float(lat), float(lon))


def parse_graph(osm_json):
    """Nodes `{id: (lat, lon)}` and a two-way adjacency list
    `{id: [(other_id, cost, terrain), ...]}` from an Overpass answer.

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
            cost = haversine_m(nodes[u], nodes[v]) * weight
            edges.setdefault(u, []).append((v, cost, terrain))
            edges.setdefault(v, []).append((u, cost, terrain))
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


def _nearest(nodes, edges, point):
    best, best_d = None, math.inf
    for nid in edges:
        d = haversine_m(point, nodes[nid])
        if d < best_d:
            best, best_d = nid, d
    return best, best_d


def _route_terrain(metres_by_terrain) -> str:
    # The roughest class with more than 100 m of it: a short flight of steps
    # in a park does not make the whole walk rough.
    for terrain in _ORDER:
        if metres_by_terrain.get(terrain, 0.0) > _TERRAIN_MIN_STRETCH_M:
            return terrain
    return "normal"


def find_path(osm_json, start, end, snap_m: float = 150) -> PathResult:
    """The cheapest walk (Dijkstra) between the mapped nodes nearest each
    end, or a named reason when there is none."""
    nodes, edges = parse_graph(osm_json)
    start, end = (start[0], start[1]), (end[0], end[1])

    src, d_src = _nearest(nodes, edges, start)
    if src is None or d_src > snap_m:
        return PathResult(
            reason=f"The trailhead is more than {snap_m:g} m from any mapped footpath")
    dst, d_dst = _nearest(nodes, edges, end)
    if dst is None or d_dst > snap_m:
        return PathResult(
            reason=f"The spot is more than {snap_m:g} m from any mapped footpath")

    best = {src: 0.0}
    prev: dict = {}
    heap = [(0.0, src)]
    while heap:
        cost, u = heapq.heappop(heap)
        if u == dst:
            break
        if cost > best[u]:
            continue
        for v, step, terrain in edges[u]:
            c = cost + step
            if c < best.get(v, math.inf):
                best[v] = c
                prev[v] = (u, terrain)
                heapq.heappush(heap, (c, v))
    if dst not in best:
        return PathResult(reason="No mapped footpath connects the trailhead to the spot")

    chain = [dst]
    metres: dict = {}
    while chain[-1] != src:
        u, terrain = prev[chain[-1]]
        # Metres, not cost: a road's 1.3x is a preference, not distance.
        metres[terrain] = metres.get(terrain, 0.0) + haversine_m(
            nodes[u], nodes[chain[-1]])
        chain.append(u)
    chain.reverse()
    return PathResult(points=[start] + [nodes[n] for n in chain] + [end],
                      terrain=_route_terrain(metres))


def _usable(body) -> bool:
    if not isinstance(body, dict) or not isinstance(body.get("elements"), list):
        return False
    # Overpass reports its own timeouts and memory limits as a 200 with a
    # remark and whatever partial elements it had. A partial network can
    # invent a "no footpath connects" answer, so it counts as a failure.
    remark = body.get("remark")
    return not (isinstance(remark, str) and "error" in remark.lower())


def fetch_osm(a, b, http_get) -> dict | None:
    """The first mirror's usable answer, or None when every mirror failed."""
    query = build_query(a, b)
    for url in OVERPASS_URLS:
        try:
            body = http_get(url, data={"data": query},
                            timeout=_OVERPASS_HTTP_TIMEOUT_S)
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
