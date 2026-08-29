"""Notable places from Wikidata, whose data is CC0.

One SPARQL query per destination bounding box, asking only for things this
package can actually use: a name, coordinates, what kind of place it is, how
widely it is written about, and a description where one exists. Opening hours,
ratings and visit durations are NOT requested -- Wikidata does not carry them
reliably, and a half-populated field here would become a wrong fact on a
traveller's screen.

The network lives behind `http_get`, injected, so every test in this package
runs without a socket.
"""

from __future__ import annotations

import json
import urllib.parse
import urllib.request

from .types import ExternalPlace

_ENDPOINT = "https://query.wikidata.org/sparql"
# Wikimedia's user-agent policy wants a contactable URL or address, and it is
# enforced: the same query that returns 374 KB with the form below was refused
# outright when the agent named the app but gave no way to reach anyone.
_USER_AGENT = ("GoYo-App/1.0 (https://goyonders.com; contact@goyonders.com) "
               "python-urllib")
_TIMEOUT_SECONDS = 20
# Enough to cover a city's worth of notable places without asking the public
# endpoint to do heavy work on GoYo's behalf.
# Rows, not places: each place repeats once per type it has, so this is
# roughly three times the number of distinct places that come back.
_LIMIT = 400

# The Wikidata types worth putting on an itinerary, mapped to the vocabulary
# scoring.py understands. Every id here was looked up against Wikidata rather
# than recalled, because a wrong one fails silently -- it simply matches
# nothing, and the result is a thinner candidate list with no error anywhere.
_CLASSES = {
    "Q23413": "castle",
    "Q33506": "museum",
    "Q17431399": "museum",           # national museum
    "Q1007870": "gallery",           # art gallery
    "Q207694": "gallery",            # art museum
    "Q16970": "church",              # church building
    "Q2977": "cathedral",
    "Q56242215": "cathedral",        # Catholic cathedral
    "Q16560": "palace",
    "Q1802963": "palace",            # mansion
    "Q22698": "park",
    "Q1107656": "garden",
    "Q4989906": "monument",
    "Q570116": "tourist_attraction",
    "Q839954": "archaeological_site",
    "Q19860854": "archaeological_site",   # destroyed building or structure
    "Q174782": "square",
    "Q12280": "bridge",
    "Q40080": "beach",
    "Q43501": "zoo",
    "Q2416723": "theme_park",
    "Q194195": "theme_park",         # amusement park
    "Q24354": "theatre",             # theatre building
    "Q483110": "stadium",
    "Q1329623": "cultural_centre",
    "Q35112127": "historic_landmark",     # historic building
    "Q2065736": "historic_landmark",      # cultural property
    "Q3947": "house",
    "Q1497364": "building",          # building complex
    "Q41176": "building",
}

# How many Wikipedia language editions make a place worth considering, tried
# in order until enough places come back.
#
# Strictest FIRST, deliberately. The box service plus ORDER BY sitelinks makes
# the endpoint sort everything that matches, so the cost is set by how many
# match: a Paris-sized box at a floor of 2 took 65 seconds and came back 504,
# while the same query for Edinburgh answered in a few. Asking for the
# genuinely famous places is cheap everywhere, and the floor is only lowered
# where a smaller place needs it.
_SITELINK_FLOORS = (12, 5, 2)

# Below this many results, try the next floor down.
_ENOUGH_PLACES = 25


def build_query(south: float, north: float, west: float, east: float,
                min_sitelinks: int = _SITELINK_FLOORS[-1]) -> str:
    """SPARQL for the best-known places inside a bounding box.

    Notability is decided by how many Wikipedia editions write about a place
    (`wikibase:sitelinks`, a precomputed count), not by walking a class
    hierarchy. An earlier version asked for `wdt:P31/wdt:P279*` over seventeen
    classes and the public endpoint answered 429 every time -- that closure is
    real work per row, and a trivial query from the same address succeeded,
    which is how the cost rather than the address was identified as the
    problem.

    Filtering on sitelinks is also closer to what was actually asked for:
    "important/famous places", rather than "things belonging to a list of
    types". The type is still read where Wikidata states one directly, to
    categorise the result; an unrecognised type simply scores neutral.
    """
    # Space-separated: this is a VALUES block, not NOT IN's comma-separated
    # expression list. Getting that backwards is a 400 the endpoint reports as
    # a bare error page.
    class_values = " ".join(f"wd:{qid}" for qid in _CLASSES)
    # A POSITIVE type filter, joined on direct P31.
    #
    # Two earlier shapes were tried against the live endpoint and both were
    # wrong. `wdt:P31/wdt:P279*` over the same classes is real work per row and
    # the endpoint answered 429 every time. Dropping the type filter entirely
    # and keeping only a sitelink threshold did return 272 places, but they
    # included Midlothian, the Eurovision Song Contest 1972 and a knighted
    # penguin -- notable things with coordinates are not places to visit.
    #
    # Direct P31 is cheap and precise. It misses an item typed only by a
    # subclass nobody listed here, which is a thinner list rather than a wrong
    # one, and the right trade in a layer that must never invent a stop.
    return f"""
SELECT ?item ?itemLabel ?itemAltLabel ?itemDescription ?coord ?class ?sitelinks
WHERE {{
  SERVICE wikibase:box {{
    ?item wdt:P625 ?coord .
    bd:serviceParam wikibase:cornerSouthWest "Point({west} {south})"^^geo:wktLiteral .
    bd:serviceParam wikibase:cornerNorthEast "Point({east} {north})"^^geo:wktLiteral .
  }}
  ?item wikibase:sitelinks ?sitelinks .
  FILTER(?sitelinks >= {min_sitelinks})
  VALUES ?class {{ {class_values} }}
  ?item wdt:P31 ?class .
  SERVICE wikibase:label {{ bd:serviceParam wikibase:language "en". }}
}}
ORDER BY DESC(?sitelinks)
LIMIT {_LIMIT}
""".strip()


def _default_http_get(url: str) -> bytes:
    request = urllib.request.Request(
        url, headers={"User-Agent": _USER_AGENT, "Accept": "application/sparql-results+json"})
    with urllib.request.urlopen(request, timeout=_TIMEOUT_SECONDS) as response:
        return response.read()


def fetch_places(bbox, http_get=None) -> list[ExternalPlace]:
    """Notable places inside `bbox`, or [] if anything at all goes wrong.

    Deliberately broad failure handling: an unreachable endpoint, a timeout, a
    rate-limit page, a body that is not the JSON shape expected -- all mean the
    same thing to the caller, "no online knowledge right now", and the trip is
    built from GoYo's own places exactly as before.
    """
    south, north, west, east = bbox
    getter = http_get or _default_http_get

    rows = None
    for floor in _SITELINK_FLOORS:
        query = build_query(south, north, west, east, min_sitelinks=floor)
        url = f"{_ENDPOINT}?format=json&query={urllib.parse.quote(query)}"
        try:
            payload = json.loads(getter(url).decode("utf-8"))
            candidate_rows = payload["results"]["bindings"]
            if not isinstance(candidate_rows, list):
                raise ValueError("SPARQL bindings were not a list")
        except Exception:
            # A floor the endpoint could not answer in time. A LOWER one is
            # strictly more expensive, so there is nothing to gain by
            # continuing down the ladder.
            break
        rows = candidate_rows
        if len(candidate_rows) >= _ENOUGH_PLACES:
            break
    if rows is None:
        return []

    # One row per P31 value, so a place with four types arrives four times.
    # Collapsed here rather than in the query, keeping whichever row named a
    # type this package recognises -- Edinburgh Castle arrives as castle,
    # museum, archaeological site and untyped, and "castle" is the useful one.
    by_id: dict[str, ExternalPlace] = {}
    for row in rows:
        # Guard each row on its own: one malformed record must cost that
        # record, not every place in the city.
        try:
            place = _to_place(row)
        except Exception:
            continue
        if place is None:
            continue
        seen = by_id.get(place.external_id)
        if seen is None or (seen.category is None and place.category is not None):
            by_id[place.external_id] = place
    return list(by_id.values())


def _to_place(row: dict) -> ExternalPlace | None:
    uri = (row.get("item") or {}).get("value") or ""
    qid = uri.rsplit("/", 1)[-1]
    name = ((row.get("itemLabel") or {}).get("value") or "").strip()
    # An unlabelled item comes back as its own Q-number; that is an id, not a
    # name, and it must never reach a traveller's screen.
    if not qid or not name or name == qid:
        return None

    lat, lon = _parse_point((row.get("coord") or {}).get("value"))
    class_uri = (row.get("class") or {}).get("value") or ""
    category = _CLASSES.get(class_uri.rsplit("/", 1)[-1])

    description = ((row.get("itemDescription") or {}).get("value") or "").strip()
    # The label service returns alt labels as one comma-joined string.
    raw_alts = ((row.get("itemAltLabel") or {}).get("value") or "")
    alternatives = [a.strip() for a in raw_alts.split(",") if a.strip()]

    try:
        sitelinks = int((row.get("sitelinks") or {}).get("value") or 0)
    except (TypeError, ValueError):
        sitelinks = 0

    return ExternalPlace(
        name=name,
        source="wikidata",
        external_id=qid,
        lat=lat,
        lon=lon,
        description=description or None,
        category=category,
        source_url=uri or None,
        alternative_names=alternatives[:8],
        sitelink_count=sitelinks,
    )


def _parse_point(value: str | None) -> tuple[float | None, float | None]:
    """"Point(-3.1999 55.9486)" -> (55.9486, -3.1999). Note the order: WKT is
    longitude first, which is the opposite of every other coordinate in this
    codebase and an easy way to put a castle in the sea."""
    if not value:
        return None, None
    try:
        inner = value[value.index("(") + 1:value.index(")")]
        lon_text, lat_text = inner.split()
        lat, lon = float(lat_text), float(lon_text)
    except (ValueError, IndexError):
        return None, None
    if not (-90 <= lat <= 90) or not (-180 <= lon <= 180):
        return None, None
    return lat, lon
