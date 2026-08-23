"""Spec for itinerary/weather.py -- Open-Meteo fetch + suitability (Task B1, RED).

This module does not implement anything; it is the executable spec that
itinerary/weather.py must satisfy. It is written and run BEFORE weather.py
exists, so collecting it currently fails on import -- that failure is the
expected "RED" state of this task.

--------------------------------------------------------------------------
Spec: itinerary/weather.py must expose

    DayWeather
        Frozen dataclass: date (ISO string), precipitation_mm, temp_max_c,
        temp_min_c, wind_max_kmh. What fetch_weather() hands back per date
        and what suitability() reads.

    fetch_weather(lat, lon, start_date, end_date) -> dict[str, DayWeather]
        Calls Open-Meteo's free /v1/forecast endpoint (no API key) via the
        module's own `_http_get(url) -> bytes` boundary -- the one seam
        these tests monkeypatch to stay off the network entirely. Returns a
        dict keyed by ISO date string.

        ANY failure -- network error/timeout, non-200, malformed JSON, a
        response missing the fields this function needs -- must degrade to
        {} ("no forecast"), and must NEVER raise. The itinerary planner has
        to keep working when Open-Meteo is unreachable.

        Cached in a module-level dict keyed on (rounded lat, rounded lon,
        start_date, end_date). Coordinates round to 2dp (~1km) so nearby
        candidates in the same trip -- and the same trip re-planned after a
        filter tweak -- share one cache entry instead of one fetch each.

    suitability(category_names, day_weather) -> float
        Pure function, 0..1. `day_weather` is a DayWeather or None.

        None (no forecast) -> 0.5 exactly, for EVERY category list alike --
        see weather.py's docstring for why neutral, and why 0.5 specifically.

        Outdoor-leaning categories (matched by a keyword heuristic over the
        free-form category name, e.g. "park", "trail", "beach") score lower
        as precipitation/wind get worse. Indoor-leaning categories (e.g.
        "museum", "gallery") are never penalised by bad weather, and are
        mildly favoured by it. A category matching neither list, or both,
        reads as neutral / a blend respectively -- never a crash.
--------------------------------------------------------------------------
"""

import json

import pytest

# This import is the RED failure: itinerary/weather.py does not exist yet.
from itinerary import weather


@pytest.fixture(autouse=True)
def _clear_cache():
    # The forecast cache is module-level by design (see weather.py) so it
    # actually persists between calls within a process -- exactly what the
    # cache tests below check. That means it must NOT persist BETWEEN tests,
    # or an earlier test's cached entry would silently make a later test's
    # assertion about call counts meaningless.
    weather._forecast_cache.clear()
    yield
    weather._forecast_cache.clear()


def _sample_json_bytes():
    # Shape of a real Open-Meteo /v1/forecast response, trimmed to the
    # daily fields weather.py reads.
    payload = {
        "latitude": 51.5,
        "longitude": -0.14,
        "daily": {
            "time": ["2026-07-01", "2026-07-02"],
            "precipitation_sum": [0.0, 12.4],
            "temperature_2m_max": [22.1, 18.4],
            "temperature_2m_min": [14.2, 13.1],
            "wind_speed_10m_max": [11.3, 34.7],
        },
    }
    return json.dumps(payload).encode("utf-8")


# ── fetch_weather: parsing ───────────────────────────────────────────────

def test_fetch_weather_parses_a_normal_response(monkeypatch):
    monkeypatch.setattr(weather, "_http_get", lambda url: _sample_json_bytes())

    result = weather.fetch_weather(51.5074, -0.1278, "2026-07-01", "2026-07-02")

    assert set(result.keys()) == {"2026-07-01", "2026-07-02"}
    day1 = result["2026-07-01"]
    assert isinstance(day1, weather.DayWeather)
    assert day1.precipitation_mm == 0.0
    assert day1.temp_max_c == 22.1
    assert day1.temp_min_c == 14.2
    assert day1.wind_max_kmh == 11.3
    day2 = result["2026-07-02"]
    assert day2.precipitation_mm == 12.4
    assert day2.wind_max_kmh == 34.7


# ── fetch_weather: the degrade-to-no-forecast path must never raise ─────

def test_fetch_weather_degrades_to_no_forecast_on_network_error(monkeypatch):
    def _boom(url):
        raise TimeoutError("simulated network timeout")

    monkeypatch.setattr(weather, "_http_get", _boom)

    result = weather.fetch_weather(10.0, 20.0, "2026-01-01", "2026-01-02")

    assert result == {}


def test_fetch_weather_degrades_to_no_forecast_on_malformed_json(monkeypatch):
    monkeypatch.setattr(weather, "_http_get", lambda url: b"not valid json {{{")

    result = weather.fetch_weather(11.0, 21.0, "2026-01-01", "2026-01-02")

    assert result == {}


def test_fetch_weather_degrades_to_no_forecast_on_missing_fields(monkeypatch):
    # Open-Meteo returns a "daily"-less error shape (e.g. bad params) rather
    # than a transport-level failure -- this must degrade the same way.
    broken = json.dumps({"error": True, "reason": "bad params"}).encode("utf-8")
    monkeypatch.setattr(weather, "_http_get", lambda url: broken)

    result = weather.fetch_weather(12.0, 22.0, "2026-01-01", "2026-01-02")

    assert result == {}


# ── fetch_weather: caching ───────────────────────────────────────────────

def test_fetch_weather_cache_prevents_a_second_fetch_for_the_same_key(monkeypatch):
    calls = []

    def _counting_fetch(url):
        calls.append(url)
        return _sample_json_bytes()

    monkeypatch.setattr(weather, "_http_get", _counting_fetch)

    first = weather.fetch_weather(13.0, 23.0, "2026-07-01", "2026-07-02")
    second = weather.fetch_weather(13.0, 23.0, "2026-07-01", "2026-07-02")

    assert len(calls) == 1
    assert first == second


def test_fetch_weather_cache_key_rounds_coordinates(monkeypatch):
    calls = []

    def _counting_fetch(url):
        calls.append(url)
        return _sample_json_bytes()

    monkeypatch.setattr(weather, "_http_get", _counting_fetch)

    weather.fetch_weather(14.001, 24.001, "2026-07-01", "2026-07-02")
    # Rounds to the same 2dp key as above -- must reuse the cache entry
    # rather than issue a second fetch for a street-level difference.
    weather.fetch_weather(14.004, 24.004, "2026-07-01", "2026-07-02")

    assert len(calls) == 1


# ── suitability: None weather is neutral, not optimistic or pessimistic ──

def test_suitability_with_no_forecast_is_neutral_within_each_kind():
    # Superseded a earlier version of this test that required one flat 0.5
    # for every category. Code review showed that was biased, not neutral:
    # indoor places only ever score 0.75-1.0, so a flat 0.5 ranked them below
    # anything a real forecast could produce. "Neutral" now means the
    # midpoint of that category's OWN range.
    outdoor = weather.suitability(["City Park"], None)
    indoor = weather.suitability(["Museum"], None)
    unclassified = weather.suitability(["Souvenir Shop"], None)

    assert outdoor == 0.5                       # its range is 0.0-1.0
    assert indoor == pytest.approx(0.875)       # its range is 0.75-1.0
    assert unclassified == 0.5                  # no keyword match, no opinion


# ── suitability: ordering properties (not exact floats) ─────────────────

def test_suitability_outdoor_place_scores_lower_in_rain_than_in_sun():
    sunny = weather.DayWeather(
        date="2026-07-01", precipitation_mm=0.0, temp_max_c=24.0, temp_min_c=15.0, wind_max_kmh=8.0)
    stormy = weather.DayWeather(
        date="2026-07-02", precipitation_mm=25.0, temp_max_c=16.0, temp_min_c=12.0, wind_max_kmh=15.0)

    sunny_score = weather.suitability(["Nature Trail"], sunny)
    stormy_score = weather.suitability(["Nature Trail"], stormy)

    assert stormy_score < sunny_score


def test_suitability_indoor_place_is_not_penalised_by_rain():
    sunny = weather.DayWeather(
        date="2026-07-01", precipitation_mm=0.0, temp_max_c=24.0, temp_min_c=15.0, wind_max_kmh=8.0)
    stormy = weather.DayWeather(
        date="2026-07-02", precipitation_mm=25.0, temp_max_c=16.0, temp_min_c=12.0, wind_max_kmh=15.0)

    sunny_score = weather.suitability(["Art Museum"], sunny)
    stormy_score = weather.suitability(["Art Museum"], stormy)

    assert stormy_score >= sunny_score


def test_suitability_unrecognized_category_is_neutral_regardless_of_weather():
    stormy = weather.DayWeather(
        date="2026-07-02", precipitation_mm=25.0, temp_max_c=16.0, temp_min_c=12.0, wind_max_kmh=15.0)

    assert weather.suitability(["Souvenir Shop"], stormy) == 0.5


def test_suitability_category_matching_both_lists_blends_between_pure_outdoor_and_indoor():
    stormy = weather.DayWeather(
        date="2026-07-02", precipitation_mm=25.0, temp_max_c=16.0, temp_min_c=12.0, wind_max_kmh=15.0)

    outdoor_score = weather.suitability(["Park"], stormy)
    indoor_score = weather.suitability(["Museum"], stormy)
    # "Indoor Garden" matches both the outdoor keyword "garden" and the
    # indoor keyword "indoor" -- it should land between the two pure cases,
    # not collapse to either extreme.
    mixed_score = weather.suitability(["Indoor Garden"], stormy)

    assert outdoor_score <= mixed_score <= indoor_score


def test_suitability_is_always_within_0_and_1():
    extreme = weather.DayWeather(
        date="2026-07-02", precipitation_mm=500.0, temp_max_c=5.0, temp_min_c=-5.0, wind_max_kmh=300.0)

    for categories in (["Nature Trail"], ["Museum"], ["Indoor Garden"], ["Souvenir Shop"], []):
        score = weather.suitability(categories, extreme)
        assert 0.0 <= score <= 1.0


# ── Added after code review found the no-forecast value biased against indoor ─

def test_no_forecast_scores_each_kind_at_its_own_average():
    # An indoor place can only ever score 0.75-1.0. Giving it the same flat
    # 0.5 an outdoor place gets would rank every museum below what ANY real
    # weather would have produced, purely because the forecast was missing.
    indoor_unknown = weather.suitability(["Museum"], None)
    outdoor_unknown = weather.suitability(["Nature"], None)

    fine = weather.DayWeather(date="2026-07-01", precipitation_mm=0.0,
                              temp_max_c=22.0, temp_min_c=14.0, wind_max_kmh=5.0)
    foul = weather.DayWeather(date="2026-07-01", precipitation_mm=40.0,
                              temp_max_c=6.0, temp_min_c=2.0, wind_max_kmh=70.0)

    # Unknown weather must sit BETWEEN the best and worst a real forecast
    # could give that same category — never outside that range.
    assert (weather.suitability(["Museum"], foul) <= indoor_unknown
            <= weather.suitability(["Museum"], fine)) or (
           weather.suitability(["Museum"], fine) <= indoor_unknown
            <= weather.suitability(["Museum"], foul))
    assert (weather.suitability(["Nature"], foul) <= outdoor_unknown
            <= weather.suitability(["Nature"], fine))

    # And an unknown forecast must not flip the ordinary-day ranking: an
    # indoor place still outranks a rained-off outdoor one.
    assert indoor_unknown > outdoor_unknown


def test_unrecognised_category_still_gets_a_flat_neutral_without_a_forecast():
    # No keyword match means no weather opinion to average, so the flat
    # neutral remains the honest answer here.
    assert weather.suitability(["Curling Rink Of Mystery"], None) == weather._NEUTRAL_SUITABILITY


# --------------------------------------------------------------------------
# cache lifetime -- a module-level dict that never forgets is a slow leak
# --------------------------------------------------------------------------

def test_a_fresh_forecast_is_served_from_cache(monkeypatch):
    calls = []

    def counting_get(url):
        calls.append(url)
        return _sample_json_bytes()

    monkeypatch.setattr(weather, "_http_get", counting_get)
    weather._forecast_cache.clear()

    weather.fetch_weather(55.95, -3.19, "2026-07-01", "2026-07-02")
    weather.fetch_weather(55.95, -3.19, "2026-07-01", "2026-07-02")

    assert len(calls) == 1


def test_a_stale_forecast_is_refetched_rather_than_served_forever(monkeypatch):
    """The cache had no expiry, so a long-lived worker planned every trip
    against whatever forecast it happened to start with."""
    calls = []

    def counting_get(url):
        calls.append(url)
        return _sample_json_bytes()

    monkeypatch.setattr(weather, "_http_get", counting_get)
    weather._forecast_cache.clear()
    weather.fetch_weather(55.95, -3.19, "2026-07-01", "2026-07-02")

    # Age the stored entry past the TTL, rather than sleeping through it.
    key, (stored_at, value) = next(iter(weather._forecast_cache.items()))
    weather._forecast_cache[key] = (stored_at - weather._CACHE_TTL_SECONDS - 1, value)

    weather.fetch_weather(55.95, -3.19, "2026-07-01", "2026-07-02")

    assert len(calls) == 2


def test_the_cache_cannot_grow_without_bound(monkeypatch):
    """The key includes coordinates AND dates, so every new area or date range
    a traveller tried used to add an entry that stayed for the life of the
    process."""
    monkeypatch.setattr(weather, "_http_get", lambda url: _sample_json_bytes())
    weather._forecast_cache.clear()

    for i in range(weather._CACHE_MAX_ENTRIES + 40):
        weather.fetch_weather(i * 0.01, 0.0, "2026-07-01", "2026-07-02")

    assert len(weather._forecast_cache) <= weather._CACHE_MAX_ENTRIES
