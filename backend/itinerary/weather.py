"""Weather fetch + weather-based suitability scoring (Task B1, GREEN).

The itinerary planner needs two things weather-related: a per-day forecast
for the trip's Area (so a day plan can warn "rain expected Tuesday"), and a
way to prefer indoor places on a wet day / outdoor ones on a fine day. This
module provides both, and only this: it does not decide WHICH candidates go
where -- that is the scoring/scheduling stages' job, using the numbers this
module hands them.

Pure module: no DB session, no main.py import, no third-party imports. Only
`_http_get` touches the network, and it is the one seam test_weather.py
monkeypatches -- everything else here is either pure parsing or a pure
function, unit-testable without booting the app (see itinerary/__init__.py's
module docstring for why that separation matters).
"""

from __future__ import annotations

import json as pyjson
import time
import urllib.parse
import urllib.request
from dataclasses import dataclass

_FORECAST_URL = "https://api.open-meteo.com/v1/forecast"
_TIMEOUT_SECONDS = 8  # matches the short-timeout house pattern main.py uses for Nominatim/Overpass
_USER_AGENT = "GoYo-App/1.0"

# A forecast isn't street-specific -- rounding to 2 decimal places (~1.1km
# at the equator) lets several candidates in the same neighbourhood, or the
# same trip re-planned after a filter tweak, share one cache entry/fetch
# instead of firing one request each.
_COORD_ROUND_DP = 2


@dataclass(frozen=True)
class DayWeather:
    """One date's forecast summary -- what fetch_weather() hands back per
    date and what suitability() reads."""

    date: str  # ISO date, e.g. "2026-07-01"
    precipitation_mm: float
    temp_max_c: float
    temp_min_c: float
    wind_max_kmh: float


# Module-level cache: (rounded lat, rounded lon, start_date, end_date) ->
# {date: DayWeather}. A trip gets re-planned repeatedly as the traveller
# tweaks filters, and the forecast does not meaningfully change minute to
# minute, so there is no reason to hit Open-Meteo again for the same
# area/date-range within a process's lifetime. Only successful fetches are
# cached (see fetch_weather) so a transient outage doesn't get "stuck".
_forecast_cache: dict[tuple[float, float, str, str], tuple[float, dict[str, DayWeather]]] = {}

# How long a cached forecast stays usable. A forecast genuinely does move --
# not minute to minute, but a day-old one for tomorrow is worth re-fetching,
# and an entry that never expires means a long-lived worker plans against a
# forecast from whenever it happened to start.
_CACHE_TTL_SECONDS = 6 * 3600

# ...and a ceiling, because the key includes coordinates and dates: every new
# area or date range a traveller tries adds an entry that previously stayed
# for the life of the process. Unbounded growth in a module-level dict is a
# memory leak with a slow fuse.
_CACHE_MAX_ENTRIES = 256


def _cache_get(key):
    entry = _forecast_cache.get(key)
    if entry is None:
        return None
    stored_at, value = entry
    if time.time() - stored_at > _CACHE_TTL_SECONDS:
        _forecast_cache.pop(key, None)
        return None
    return value


def _cache_put(key, value) -> None:
    if len(_forecast_cache) >= _CACHE_MAX_ENTRIES:
        # Drop the oldest. dicts keep insertion order, so the first key is the
        # least recently STORED -- good enough for a cache whose entries all
        # expire on the same clock anyway.
        _forecast_cache.pop(next(iter(_forecast_cache)), None)
    _forecast_cache[key] = (time.time(), value)


def _http_get(url: str) -> bytes:
    """The one network boundary in this module -- tests monkeypatch this
    function to stay off the network entirely, matching the request/response
    shape main.py's Nominatim/Overpass calls use (User-Agent header, short
    timeout, plain urllib -- no new dependency)."""
    req = urllib.request.Request(url, headers={"User-Agent": _USER_AGENT})
    with urllib.request.urlopen(req, timeout=_TIMEOUT_SECONDS) as response:
        return response.read()


def fetch_weather(lat: float, lon: float, start_date: str, end_date: str) -> dict[str, DayWeather]:
    """Fetch a daily forecast summary for [start_date, end_date] at (lat, lon)
    from Open-Meteo (free, no API key). Returns {date: DayWeather}.

    ANY failure -- timeout, connection error, non-200 (urlopen raises
    HTTPError for those), malformed JSON, or a response missing/mis-shaped
    the fields this function needs -- degrades to {} ("no forecast") rather
    than raising. The itinerary planner must still produce a plan when
    Open-Meteo is down or rate-limiting; a missing forecast is a routine,
    expected outcome here, not an exceptional one.
    """
    key = (round(lat, _COORD_ROUND_DP), round(lon, _COORD_ROUND_DP), start_date, end_date)
    cached = _cache_get(key)
    if cached is not None:
        return cached

    url = _FORECAST_URL + "?" + urllib.parse.urlencode({
        "latitude": lat,
        "longitude": lon,
        "start_date": start_date,
        "end_date": end_date,
        "timezone": "auto",
        "daily": "precipitation_sum,temperature_2m_max,temperature_2m_min,wind_speed_10m_max",
    })

    try:
        raw = _http_get(url)
        data = pyjson.loads(raw.decode("utf-8"))
        daily = data["daily"]
        dates = daily["time"]
        precip = daily["precipitation_sum"]
        temp_max = daily["temperature_2m_max"]
        temp_min = daily["temperature_2m_min"]
        wind_max = daily["wind_speed_10m_max"]

        result: dict[str, DayWeather] = {}
        for i, date in enumerate(dates):
            result[date] = DayWeather(
                date=date,
                precipitation_mm=float(precip[i]),
                temp_max_c=float(temp_max[i]),
                temp_min_c=float(temp_min[i]),
                wind_max_kmh=float(wind_max[i]),
            )
    except Exception:
        # Broad on purpose, matching main.py's Nominatim/Overpass helpers:
        # URLError/timeout, HTTPError (non-200), JSONDecodeError, and
        # KeyError/IndexError/TypeError (missing or short field lists) are
        # all the same "no forecast" outcome from the caller's point of
        # view, and none of them should abort an itinerary build.
        return {}

    _cache_put(key, result)
    return result


# ── Outdoor/indoor keyword heuristic ─────────────────────────────────────
#
# GoYo categories are free-form strings an admin typed in ("City Park",
# "Escape Room", "Botanical Garden") -- there is no fixed taxonomy to switch
# on. This is a plain substring heuristic over that free text, NOT a
# classifier: it only recognizes categories that happen to contain one of
# these words, in either direction, and a category can match both lists (a
# "Garden Museum") or neither (a plain "Restaurant" chain name with no
# descriptive word) -- both are handled explicitly below rather than
# guessed at.
_OUTDOOR_KEYWORDS = (
    "park", "garden", "beach", "hike", "hiking", "trail", "nature",
    "viewpoint", "outdoor", "lake", "mountain", "forest", "zoo", "picnic",
    "walk", "waterfall", "camp", "wildlife",
)
_INDOOR_KEYWORDS = (
    "museum", "gallery", "indoor", "mall", "shopping", "cinema", "theatre",
    "theater", "aquarium", "arcade", "spa", "restaurant", "cafe", "café",
    "bar", "pub", "library",
)

# The exact midpoint of the 0..1 range. When there is no forecast, this
# module must not manufacture information the fetch didn't provide: 1.0
# would optimistically assume sunshine for every outdoor category (steering
# the scorer toward unverified good weather), and 0.0 would pessimistically
# punish outdoor places whenever Open-Meteo merely failed to answer, neither
# of which is true. 0.5 is the only value that leaves ranking untouched by
# weather when weather is genuinely unknown -- every category gets the same
# score, so nothing about the plan changes because of it.
_NEUTRAL_SUITABILITY = 0.5

# Precipitation/wind thresholds bounding the "fine" -> "miserable" ramp used
# to penalise outdoor places. Chosen to read as ordinary English: a dry,
# breezy day is fine; 10mm+ of rain is a proper wet day, not a passing
# shower; 50kmh+ wind is gale-force and unpleasant/unsafe outdoors.
_RAIN_FINE_MM = 0.0
_RAIN_MISERABLE_MM = 10.0
_WIND_FINE_KMH = 20.0
_WIND_MISERABLE_KMH = 50.0

# How much bad weather can nudge an indoor place upward. Indoor places are
# "largely unaffected" by weather, not driven by it, so the bonus is capped
# well below the ceiling an outdoor place reaches on a perfect day.
_INDOOR_BASE_SUITABILITY = 0.75
_INDOOR_BAD_WEATHER_BONUS = 0.25


def suitability(category_names: list[str], day_weather: DayWeather | None) -> float:
    """How well one place's categories suit a day's forecast, 0..1 -- higher
    is a better fit. Pure function: same inputs, same output, no I/O.

    `day_weather` is None when there is no forecast for that day (fetch
    failed, or the date fell outside Open-Meteo's horizon). That returns the
    MIDPOINT OF THAT CATEGORY'S OWN RANGE, not one flat value for everything:
    an indoor place only ever scores 0.75-1.0, so handing it the same 0.5 an
    outdoor place gets would rank every museum below what any real weather
    would have given it, purely because the forecast was missing. Scoring
    each category at its own average leaves the ranking where an ordinary
    day would put it.
    """
    is_outdoor, is_indoor = _classify(category_names)

    if day_weather is None:
        if not is_outdoor and not is_indoor:
            return _NEUTRAL_SUITABILITY
        best = _scores_at_penalty(0.0, is_outdoor, is_indoor)
        worst = _scores_at_penalty(1.0, is_outdoor, is_indoor)
        return _clamp((best + worst) / 2.0)

    if not is_outdoor and not is_indoor:
        # Nothing in the category names matches either keyword list -- an
        # unrecognized category (a chain name, a made-up admin category)
        # gets no weather opinion rather than a guessed one.
        return _NEUTRAL_SUITABILITY

    penalty = _weather_penalty(day_weather)  # 0.0 (fine) .. 1.0 (miserable)
    return _scores_at_penalty(penalty, is_outdoor, is_indoor)


def _scores_at_penalty(penalty: float, is_outdoor: bool, is_indoor: bool) -> float:
    """The score a place of this kind gets at a given weather penalty. Shared
    by the real-forecast path and the no-forecast midpoint above, so the two
    can never drift apart."""
    outdoor_score = _clamp(1.0 - penalty)
    indoor_score = _clamp(_INDOOR_BASE_SUITABILITY + _INDOOR_BAD_WEATHER_BONUS * penalty)

    if is_outdoor and not is_indoor:
        return outdoor_score
    if is_indoor and not is_outdoor:
        return indoor_score
    # Matches both lists (e.g. "Indoor Garden", "Garden Museum") -- split
    # the difference rather than arbitrarily picking one side.
    return _clamp((outdoor_score + indoor_score) / 2.0)


def _classify(category_names: list[str]) -> tuple[bool, bool]:
    """Return (matches_outdoor, matches_indoor) via substring search over
    the lower-cased, space-joined category names. See the keyword-list
    comment above -- this is deliberately a heuristic over free text, not a
    lookup against a fixed taxonomy."""
    joined = " ".join((name or "").lower() for name in category_names)
    is_outdoor = any(keyword in joined for keyword in _OUTDOOR_KEYWORDS)
    is_indoor = any(keyword in joined for keyword in _INDOOR_KEYWORDS)
    return is_outdoor, is_indoor


def _weather_penalty(day_weather: DayWeather) -> float:
    """0.0 (fine) .. 1.0 (miserable), for penalising outdoor places.

    Takes the WORSE of the rain ramp and the wind ramp, not their average --
    a calm downpour is still a washed-out visit, and a dry gale still ruins
    a viewpoint, so either one alone should be able to drive the penalty to
    its full value.
    """
    rain_ratio = _ramp(day_weather.precipitation_mm, _RAIN_FINE_MM, _RAIN_MISERABLE_MM)
    wind_ratio = _ramp(day_weather.wind_max_kmh, _WIND_FINE_KMH, _WIND_MISERABLE_KMH)
    return max(rain_ratio, wind_ratio)


def _ramp(value: float, fine: float, miserable: float) -> float:
    """Linear 0..1 ramp from `fine` to `miserable`, clamped at both ends."""
    if miserable <= fine:
        return 0.0
    return _clamp((value - fine) / (miserable - fine))


def _clamp(value: float) -> float:
    return max(0.0, min(1.0, value))
