"""Spec for itinerary/osm_venues.py -- OSM support-venue lookup (Task B2, RED).

This module does not implement anything; it is the executable spec that
itinerary/osm_venues.py must satisfy. It is written and run BEFORE
osm_venues.py exists, so collecting it currently fails on import -- that
failure is the expected "RED" state of this task.

--------------------------------------------------------------------------
Spec: itinerary/osm_venues.py must expose

    find_food_venues(lat, lon, radius_m, limit) -> list[dict]

        Queries Overpass for amenity=restaurant|cafe|fast_food nodes/ways
        within radius_m of (lat, lon), and returns at most `limit` dicts
        shaped {name, lat, lon, kind, cuisine}.

        - Elements with no "name" tag are dropped -- an unnamed node is
          useless to show a traveller.
        - Any failure (every Overpass endpoint down, a timeout, a
          malformed response) returns [] rather than raising, so the
          scheduler can fall back to a generic meal block instead of
          blowing up the whole itinerary build.
        - Results are cached in a module-level dict keyed on the rounded
          (lat, lon, radius_m); a second call with the same key must not
          hit the network again.
        - When the first configured Overpass endpoint raises, the next
          one in the fallback list is tried before giving up.

These tests are hermetic: the HTTP call is monkeypatched out and fed a
small captured-shape Overpass JSON fixture defined right here. No test in
this file may touch the network.
--------------------------------------------------------------------------
"""

import time

import pytest

# This import is the RED failure: itinerary/osm_venues.py does not exist yet.
from itinerary import osm_venues
from itinerary.osm_venues import find_food_venues


# A trimmed but realistic Overpass response shape: a restaurant node, a cafe
# way (Overpass "out center" gives ways a "center" object instead of
# top-level lat/lon), a fast_food node, and one nameless node that must be
# filtered out.
FIXTURE_ELEMENTS = [
    {
        "type": "node",
        "id": 111,
        "lat": 51.5010,
        "lon": -0.1410,
        "tags": {"amenity": "restaurant", "name": "The Thames Bistro", "cuisine": "british"},
    },
    {
        "type": "way",
        "id": 222,
        "center": {"lat": 51.5022, "lon": -0.1399},
        "tags": {"amenity": "cafe", "name": "Corner Cafe"},
    },
    {
        "type": "node",
        "id": 333,
        "lat": 51.5031,
        "lon": -0.1388,
        "tags": {"amenity": "fast_food", "name": "Quick Bite", "cuisine": "burger"},
    },
    {
        "type": "node",
        "id": 444,
        "lat": 51.5040,
        "lon": -0.1377,
        "tags": {"amenity": "restaurant"},  # no "name" -- must be dropped
    },
]

FIXTURE_RESPONSE = {"elements": FIXTURE_ELEMENTS}


@pytest.fixture(autouse=True)
def _clear_cache():
    """Every test starts with a clean venue cache AND no active cooldown --
    otherwise test order leaks between cases and hides bugs. A test that
    exercises a failure arms the circuit breaker, and every later test would
    then get an empty result for the wrong reason."""
    osm_venues._VENUE_CACHE.clear()
    osm_venues._venues_paused_until = 0.0
    yield
    osm_venues._VENUE_CACHE.clear()
    osm_venues._venues_paused_until = 0.0


def _fake_fetch_ok(*args, **kwargs):
    return FIXTURE_RESPONSE


def test_normal_parse_returns_expected_fields(monkeypatch):
    calls = []
    monkeypatch.setattr(osm_venues, "_fetch_overpass", lambda url, query, timeout: (
        calls.append(url), FIXTURE_RESPONSE)[1])

    results = find_food_venues(51.5015, -0.1400, radius_m=500, limit=10)

    assert len(calls) == 1  # exactly one endpoint hit for a clean success
    names = {v["name"] for v in results}
    assert names == {"The Thames Bistro", "Corner Cafe", "Quick Bite"}

    bistro = next(v for v in results if v["name"] == "The Thames Bistro")
    assert bistro["lat"] == 51.5010
    assert bistro["lon"] == -0.1410
    assert bistro["kind"] == "restaurant"
    assert bistro["cuisine"] == "british"

    # The way's coordinates come from its "center" object, not top-level lat/lon.
    cafe = next(v for v in results if v["name"] == "Corner Cafe")
    assert cafe["lat"] == 51.5022
    assert cafe["lon"] == -0.1399
    assert cafe["kind"] == "cafe"

    # cuisine is optional in OSM data -- must not raise when missing.
    quick = next(v for v in results if v["name"] == "Quick Bite")
    assert quick["cuisine"] == "burger"


def test_unnamed_elements_are_filtered_out(monkeypatch):
    monkeypatch.setattr(osm_venues, "_fetch_overpass", lambda url, query, timeout: FIXTURE_RESPONSE)

    results = find_food_venues(51.5015, -0.1400, radius_m=500, limit=10)

    assert all(v["name"] for v in results)
    assert len(results) == 3  # the nameless node (id 444) is dropped


def test_limit_caps_the_result_count(monkeypatch):
    monkeypatch.setattr(osm_venues, "_fetch_overpass", lambda url, query, timeout: FIXTURE_RESPONSE)

    results = find_food_venues(51.5015, -0.1400, radius_m=500, limit=2)

    assert len(results) == 2


def test_total_failure_returns_empty_list_without_raising(monkeypatch):
    def _always_raise(url, query, timeout):
        raise TimeoutError("simulated Overpass timeout")

    monkeypatch.setattr(osm_venues, "_fetch_overpass", _always_raise)

    # Must not raise -- the scheduler falls back to a generic meal block.
    results = find_food_venues(51.5015, -0.1400, radius_m=500, limit=10)

    assert results == []


def test_malformed_response_returns_empty_list_without_raising(monkeypatch):
    # Not the {"elements": [...]} shape Overpass normally returns.
    monkeypatch.setattr(osm_venues, "_fetch_overpass", lambda url, query, timeout: {"unexpected": "shape"})

    results = find_food_venues(51.5015, -0.1400, radius_m=500, limit=10)

    assert results == []


def test_endpoint_fallback_tries_next_url_on_failure(monkeypatch):
    assert len(osm_venues.OVERPASS_URLS) >= 2, "fallback test needs at least 2 configured endpoints"

    attempted = []

    def _first_fails_second_succeeds(url, query, timeout):
        attempted.append(url)
        if url == osm_venues.OVERPASS_URLS[0]:
            raise OSError("simulated connection refused")
        return FIXTURE_RESPONSE

    monkeypatch.setattr(osm_venues, "_fetch_overpass", _first_fails_second_succeeds)

    results = find_food_venues(51.5015, -0.1400, radius_m=500, limit=10)

    assert attempted[0] == osm_venues.OVERPASS_URLS[0]
    assert osm_venues.OVERPASS_URLS[1] in attempted
    assert len(results) == 3


def test_cache_prevents_a_second_network_call_for_the_same_key(monkeypatch):
    calls = []

    def _fetch(url, query, timeout):
        calls.append(url)
        return FIXTURE_RESPONSE

    monkeypatch.setattr(osm_venues, "_fetch_overpass", _fetch)

    first = find_food_venues(51.5015, -0.1400, radius_m=500, limit=10)
    assert len(calls) == 1

    # Same point (within rounding), same radius -- must be served from cache.
    second = find_food_venues(51.50151, -0.14001, radius_m=500, limit=10)
    assert len(calls) == 1  # still 1 -- no new network call
    assert second == first


def test_cache_is_keyed_by_radius_too(monkeypatch):
    calls = []

    def _fetch(url, query, timeout):
        calls.append(url)
        return FIXTURE_RESPONSE

    monkeypatch.setattr(osm_venues, "_fetch_overpass", _fetch)

    find_food_venues(51.5015, -0.1400, radius_m=500, limit=10)
    find_food_venues(51.5015, -0.1400, radius_m=1000, limit=10)

    assert len(calls) == 2  # different radius -- must not share a cache entry


# ── Cases added after code review found the per-element parse unguarded ──────

def test_a_malformed_element_never_raises(monkeypatch):
    # Overpass mirrors include third-party proxies; a WAF page, an error body
    # or future schema drift can put something that is not a dict — or a dict
    # whose tags/center are the wrong type — into elements. Any of those used
    # to raise straight out of find_food_venues, which is the exact failure
    # this module exists to absorb.
    broken_bodies = [
        {"elements": ["not-a-dict"]},
        {"elements": [{"tags": {"amenity": "cafe", "name": "X"}, "center": ["broken"]}]},
        {"elements": [{"lat": 1.0, "lon": 2.0, "tags": ["restaurant"]}]},
        {"elements": [None]},
        {"elements": [{"lat": "north", "lon": "west", "tags": {"name": "Odd"}}]},
    ]
    for index, body in enumerate(broken_bodies):
        monkeypatch.setattr(osm_venues, "_fetch_overpass", lambda url, query, timeout, b=body: b)
        osm_venues._VENUE_CACHE.clear()
        # A unique coordinate per case so no cache entry masks the parse.
        result = osm_venues.find_food_venues(50.0 + index, 0.0, 500, 5)
        assert result == []


def test_one_good_element_survives_a_broken_neighbour(monkeypatch):
    # A single bad row must not cost the traveller every other restaurant
    # near them — degrade per element, not per response.
    body = {"elements": [
        "not-a-dict",
        {"lat": 55.95, "lon": -3.19, "tags": {"amenity": "cafe", "name": "Good Cafe"}},
    ]}
    monkeypatch.setattr(osm_venues, "_fetch_overpass", lambda url, query, timeout: body)
    osm_venues._VENUE_CACHE.clear()
    venues = osm_venues.find_food_venues(55.95, -3.19, 500, 5)
    assert [v["name"] for v in venues] == ["Good Cafe"]


def test_a_negative_limit_returns_nothing_rather_than_slicing_from_the_end(monkeypatch):
    # Python slice semantics would quietly return "all but the last one" for
    # limit=-1, which is never what a caller means.
    body = {"elements": [
        {"lat": 55.95, "lon": -3.19, "tags": {"amenity": "cafe", "name": "A"}},
        {"lat": 55.96, "lon": -3.18, "tags": {"amenity": "cafe", "name": "B"}},
    ]}
    monkeypatch.setattr(osm_venues, "_fetch_overpass", lambda url, query, timeout: body)
    osm_venues._VENUE_CACHE.clear()
    assert osm_venues.find_food_venues(55.95, -3.19, 500, -1) == []


def test_a_bad_overpass_afternoon_costs_one_lookup_not_every_meal(monkeypatch):
    """Measured on production: a cold three-day build spent 63.9 of its 66
    seconds in six venue lookups, while all 24 routing calls together took
    0.8. Two mirrors at a ten-second timeout meant every meal on the trip
    paid its own full ladder of retries.

    After one failure the rest return immediately, and the scheduler falls
    back to its generic meal block -- exactly what it already does for an
    empty result.
    """
    attempts = []

    def always_fails(*args, **kwargs):
        attempts.append(1)
        raise TimeoutError("overpass is having a day")

    monkeypatch.setattr(osm_venues, "_fetch_overpass", always_fails)

    # Six lookups, as a three-day trip with two meals a day would make.
    for i in range(6):
        assert osm_venues.find_food_venues(55.95 + i / 100, -3.19, 800, 5) == []

    # One lookup's worth of tries (one per mirror), not six.
    assert len(attempts) <= len(osm_venues.OVERPASS_URLS), attempts


def test_the_cooldown_never_hides_an_answer_already_cached(monkeypatch):
    """The pause is about not making NEW requests to a struggling service."""
    monkeypatch.setattr(osm_venues, "_fetch_overpass", _fake_fetch_ok)
    first = osm_venues.find_food_venues(55.95, -3.19, 800, 5)
    assert first

    osm_venues._venues_paused_until = time.time() + 999
    assert osm_venues.find_food_venues(55.95, -3.19, 800, 5) == first


def test_the_tags_travel_needs_are_checked_against_are_kept(monkeypatch):
    tagged = {"elements": [{
        "type": "node", "id": 9, "lat": 51.5, "lon": -0.14,
        "tags": {"amenity": "restaurant", "name": "Green Bowl", "wheelchair": "yes",
                 "diet:vegan": "only", "diet:halal": "no", "opening_hours": "Mo-Su 10:00-22:00"},
    }]}
    monkeypatch.setattr(osm_venues, "_fetch_overpass", lambda url, query, timeout: tagged)

    venue = find_food_venues(51.5, -0.14, radius_m=500, limit=10)[0]

    assert venue["wheelchair"] == "yes"
    assert venue["diet"] == {"vegan": "only", "halal": "no"}


def test_a_venue_without_those_tags_carries_none_not_a_guess(monkeypatch):
    monkeypatch.setattr(osm_venues, "_fetch_overpass", _fake_fetch_ok)

    venue = next(v for v in find_food_venues(51.5015, -0.1400, radius_m=500, limit=10)
                 if v["name"] == "Corner Cafe")

    assert venue["wheelchair"] is None
    assert venue["diet"] == {}
