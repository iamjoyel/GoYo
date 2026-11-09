"""OpenStreetMap support-venue lookup for the itinerary pipeline (Task B2).

PRODUCT DECISION -- read before adding anything else here: OpenStreetMap is a
source for SUPPORT venues only -- places to eat during a meal break. GoYo's
own curated, admin-approved `places` remain the ONLY source of sightseeing
spots and attractions in the itinerary. This module must never grow into a
second source of spots to visit; if a future stage wants more OSM categories
for that purpose, that is a deliberate product call to make explicitly, not
an incidental expansion of this file.

Today a meal break in a built itinerary is a nameless 45-minute block with
no location attached. This module turns that into a real nearby place to
eat -- looked up near wherever the traveller actually is at that hour, with
coordinates so it can be shown on the route map -- via a live Overpass
query. Later pipeline stages (not this one) decide which candidate to pick
and how it gets scheduled; this module only fetches and shapes the raw
options.

Pure module: no DB session, no main.py import, no third-party imports (see
itinerary/types.py's module docstring for why the whole package holds to
that rule). Standard library only -- urllib.request/json.

Overpass endpoint list is intentionally duplicated from main.py rather than
imported: this module may not import main.py (itinerary/ must stay
importable, and therefore testable, without booting FastAPI/SQLAlchemy), so
the only way to reuse "the same list of fallback mirrors" is to redeclare
it here.

It used to be kept in sync by hand with a second copy in main.py, which the
offline road-graph endpoint used. That endpoint went with the offline-area
downloader, so this is now the only Overpass list in the codebase.
"""

from __future__ import annotations

import json
import time
import urllib.parse
import urllib.request

# Public Overpass instances are fair-use and sometimes 504; try a few in turn.
OVERPASS_URLS = [
    "https://overpass-api.de/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
    "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
]

# Same User-Agent main.py's other Overpass calls send -- lets OSM operators
# attribute traffic to GoYo regardless of which code path made the request.
_USER_AGENT = "GoYo-App/1.0"

# Amenity tags that count as "somewhere to eat" for a meal break. Deliberately
# narrow -- bar/pub/food_court etc. are not included; widen only as a
# considered product decision, not a drive-by addition.
_FOOD_AMENITIES = ("restaurant", "cafe", "fast_food")

# Three seconds, so the two mirrors together cannot outlast the whole-request
# venue budget in main.py. A single lookup measured 11.9s at a five-second
# timeout -- the first mirror timing out and the second answering slowly --
# which blew a six-second budget on its own, because the budget is checked
# BEFORE a call and cannot interrupt one already running.
#
# A mirror that has not answered in three seconds is not going to rescue a
# one-tap build, and an empty result costs a restaurant name and nothing else.
_OVERPASS_TIMEOUT_S = 3

# When Overpass is unwell, stop asking for a while.
#
# Measured on production: a cold three-day build spent 63.9 of its 66 seconds
# in six venue lookups, while all 24 routing calls together took 0.8. With two
# mirrors and a 10-second timeout each, one bad afternoon at Overpass cost
# every meal on the trip its own full ladder of retries. After a failure the
# next lookups return immediately and the scheduler falls back to its generic
# meal block, which is what it already does for an empty result.
_VENUE_COOLDOWN_SECONDS = 120
_venues_paused_until = 0.0

# Cache per (rounded lat, rounded lon, radius_m) -- restaurants near a point
# do not change between one itinerary build and the next, and re-querying
# Overpass for the same spot on every day of a multi-day trip would be both
# slow and rude to a fair-use public service.
_VENUE_CACHE: dict = {}

# Capped and aged out for the same reason weather.py's forecast cache is: the
# key includes coordinates, so every new area a traveller tries adds an entry
# that would otherwise stay for the life of the worker. The expansion backoff
# rebuilds a day several times, so lookups arrive faster than they used to.
_VENUE_CACHE_TTL_SECONDS = 24 * 3600
_VENUE_CACHE_MAX_ENTRIES = 256


def _build_query(lat: float, lon: float, radius_m: int) -> str:
    amenity_pattern = "|".join(_FOOD_AMENITIES)
    # `around` bounds the search by radius; nwr covers node/way/relation so a
    # restaurant mapped as a building outline (a way) is not missed. "out
    # center" gives ways/relations a single center point instead of a full
    # geometry -- all we need is one coordinate to place the venue on a map.
    return (
        f"[out:json][timeout:{_OVERPASS_TIMEOUT_S}];"
        f'nwr["amenity"~"^({amenity_pattern})$"]'
        f"(around:{radius_m},{lat},{lon});"
        "out center;"
    )


def _fetch_overpass(url: str, query: str, timeout: int) -> dict:
    """One HTTP round-trip to a single Overpass endpoint. Raises on any
    network/parse problem -- callers decide what "failure" means."""
    data = urllib.parse.urlencode({"data": query}).encode("utf-8")
    req = urllib.request.Request(
        url, data=data, headers={"User-Agent": _USER_AGENT})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def _query_all_endpoints(query: str) -> dict:
    """Try each configured Overpass mirror in turn, same fallback pattern as
    main.py's road-graph lookup. Raises the last error only if every mirror
    failed -- the caller (find_food_venues) turns that into []."""
    last_err: Exception | None = None
    for url in OVERPASS_URLS:
        try:
            return _fetch_overpass(url, query, _OVERPASS_TIMEOUT_S)
        except Exception as ex:  # timeout / 504 / rate-limit -- try the next mirror
            last_err = ex
    raise last_err if last_err else RuntimeError("no Overpass endpoint configured")


def _element_coords(element: dict) -> tuple[float, float] | None:
    """A node carries lat/lon directly; a way/relation only has them under
    "center" (that's what `out center` returns). Missing either -> None,
    treated as unusable rather than crashing the whole lookup."""
    coords = _as_coords(element.get("lat"), element.get("lon"))
    if coords is not None:
        return coords
    center = element.get("center") or {}
    return _as_coords(center.get("lat"), center.get("lon"))


def _as_coords(lat, lon) -> tuple[float, float] | None:
    """Coordinates have to prove they are numbers. A non-numeric lat/lon is
    unusable rather than merely odd -- it would travel all the way into the
    route map and the distance maths before anything noticed."""
    try:
        return float(lat), float(lon)
    except (TypeError, ValueError):
        return None


def _to_venue(element: dict) -> dict | None:
    """Shape one raw Overpass element into {name, lat, lon, kind, cuisine,
    wheelchair, diet}, or None when it isn't usable (no name, no coordinates).

    `wheelchair` and `diet` (the `diet:*` tags, keyed without the prefix) are
    the raw tag values, copied and never interpreted here -- needs.py decides
    what they confirm. Most venues carry neither, and that is kept as None /
    {} rather than filled in: an untagged venue is unknown, not suitable."""
    tags = element.get("tags") or {}
    name = tags.get("name")
    if not name:
        return None  # an unnamed node is useless to show a traveller
    coords = _element_coords(element)
    if coords is None:
        return None
    lat, lon = coords
    return {
        "name": name,
        "lat": lat,
        "lon": lon,
        "kind": tags.get("amenity"),
        "cuisine": tags.get("cuisine"),
        "wheelchair": tags.get("wheelchair"),
        "diet": {key[len("diet:"):]: value for key, value in tags.items()
                 if isinstance(key, str) and key.startswith("diet:")
                 and isinstance(value, str)},
    }


def find_food_venues(lat: float, lon: float, radius_m: int, limit: int) -> list[dict]:
    """Nearby places to eat around (lat, lon), for filling in a meal break.

    Queries Overpass for amenity=restaurant|cafe|fast_food within radius_m
    metres and returns up to `limit` dicts shaped
    {name, lat, lon, kind, cuisine, wheelchair, diet}. `cuisine` and
    `wheelchair` may be None and `diet` empty -- OSM tagging of them is
    optional and inconsistent (see _to_venue).

    Any failure at all -- every mirror down, a timeout, a response that
    doesn't parse as the expected Overpass shape -- returns [] rather than
    raising. The scheduler stage falls back to today's generic meal block
    when this comes back empty, so a flaky OSM mirror degrades the plan
    instead of breaking the whole itinerary build.
    """
    global _venues_paused_until
    cache_key = (round(lat, 3), round(lon, 3), radius_m)
    entry = _VENUE_CACHE.get(cache_key)
    if entry is not None:
        stored_at, cached = entry
        if time.time() - stored_at <= _VENUE_CACHE_TTL_SECONDS:
            return cached[:max(0, limit)]
        _VENUE_CACHE.pop(cache_key, None)

    # A cached answer is always served, even while paused -- the pause is
    # about not making NEW requests to a service that is struggling.
    if time.time() < _venues_paused_until:
        return []

    query = _build_query(lat, lon, radius_m)
    try:
        response = _query_all_endpoints(query)
        elements = response["elements"]
        if not isinstance(elements, list):
            raise ValueError("Overpass response 'elements' is not a list")
    except Exception:
        # Deliberately broad: a network error, a timeout, a KeyError on a
        # malformed body, a non-list "elements" -- all mean the same thing
        # to the caller, "no venue data available right now".
        _venues_paused_until = time.time() + _VENUE_COOLDOWN_SECONDS
        return []

    venues = []
    for element in elements:
        # Guard each element separately. One malformed row -- a WAF page, a
        # proxy error body, or schema drift putting a list where a dict
        # belongs -- must cost the traveller that row, not every restaurant
        # near them, and must never escape as an exception.
        try:
            venue = _to_venue(element)
        except Exception:
            continue
        if venue is not None:
            venues.append(venue)

    if len(_VENUE_CACHE) >= _VENUE_CACHE_MAX_ENTRIES:
        # dicts keep insertion order, so the first key is the least recently
        # stored -- enough when every entry ages out on the same clock.
        _VENUE_CACHE.pop(next(iter(_VENUE_CACHE)), None)
    _VENUE_CACHE[cache_key] = (time.time(), venues)
    # Slice semantics would turn a negative limit into "all but the last few",
    # which no caller means; treat it as "none".
    return venues[:max(0, limit)]
