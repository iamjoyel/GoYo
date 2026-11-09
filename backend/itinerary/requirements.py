"""Raw trip ask -> validated TripRequirements (Task C1).

This is the pipeline's front door: the first stage every trip build passes
through, turning whatever dict the app sent (via `main.py`'s FastAPI route,
after it has already been through Pydantic/JSON parsing) into the
`TripRequirements` dataclass every later stage in `itinerary/` relies on.
Read `itinerary/types.py` for that output shape -- it is not redefined or
modified here.

Two philosophies operate side by side on purpose:

  - Structural problems (missing area, bad dates, a trip that's absurdly
    long, an id the traveller put in both must-see and avoid) are the
    caller's mistake and raise `RequirementsError` with a message a human
    could act on -- these are cases where silently guessing would produce a
    plan the traveller didn't ask for.
  - Enum-shaped fields (pace/budget_level) and free-form list
    entries fall back to a sane default instead of raising, because the
    app's request shape will outlive this backend build: a future app
    version sending a pace this build has never heard of must still get a
    plan, not a 500.
  - travel_mode is the exception: an unknown mode raises, because guessing
    one is exactly the "plan the traveller didn't ask for" case above
    (see _build_travel_mode).

Pure module: no DB session, no main.py import, no third-party imports (see
itinerary/types.py's module docstring for why the whole package holds to
that rule). Standard library only.
"""

from __future__ import annotations

import math
from datetime import date, datetime

from .types import Area, TripRequirements

# Sanity bound on trip length. Nothing in the pipeline is mathematically
# incapable of handling a longer trip, but a multi-month "trip" is almost
# certainly a client bug (e.g. a bad default date) rather than a real ask,
# and letting it through would mean silently kicking off a discovery/
# scoring/scheduling run sized for months of travel.
MAX_TRIP_DAYS = 30

_DEFAULT_DAY_START = "09:00"
_DEFAULT_DAY_END = "18:00"
_DEFAULT_DAY_WINDOW = (_DEFAULT_DAY_START, _DEFAULT_DAY_END)

# Recognised enum values, each with the documented fallback that is used
# whenever the incoming value is missing, not a string, or simply not one of
# these -- see the module docstring for why unknown values fall back rather
# than raise.
# These are the values the Flutter app and the legacy engine actually use
# (see PACE_LIMITS and ItineraryBuildRequest in main.py, and
# itinerary_state.dart). They are a contract with the client, not a
# vocabulary this module gets to invent — a value the app sends that is
# missing here silently degrades to the default and the traveller's
# choice is lost.
# How the trip was asked for -- the questionnaire, or the one-tap build.
# Unrecognised values fall back like every other enum here (see the module
# docstring): a strange mode must still produce a plan, not a 500.
_MODE_VALUES = ("guided", "quick")
_DEFAULT_MODE = "guided"

# What to do with a day's leftover time. "expand" spends it on the places
# already chosen; "add_places" is the explicit opt-in to fill it with more.
_FILL_STRATEGY_VALUES = ("expand", "add_places")
_DEFAULT_FILL_STRATEGY = "expand"

_PACE_VALUES = {"relaxed", "balanced", "packed"}
_BUDGET_LEVEL_VALUES = {"low", "medium", "high"}

_DEFAULT_PACE = "relaxed"
_DEFAULT_BUDGET_LEVEL = "medium"

# The one enum that does NOT fall back -- see _build_travel_mode. Every leg's
# travel time depends on it, so a value lost to a default is a whole plan of
# wrong times with nothing on screen to say so.
TRAVEL_MODES = ("driving", "transit", "walking", "cycling")
# Values older apps send for a canonical mode. Builds up to 1.0.1+48 send
# "bus" for the wizard's "Public transit" choice; they are in travellers'
# hands for good, so the alias stays.
_TRAVEL_MODE_ALIASES = {"bus": "transit"}
_DEFAULT_TRAVEL_MODE = "driving"

_FREE_TIME_RATIO_MIN, _FREE_TIME_RATIO_MAX = 0.0, 0.5
_EXTRA_BUFFER_MIN, _EXTRA_BUFFER_MAX = 0, 120


class RequirementsError(ValueError):
    """A trip ask that cannot be turned into a plan as given.

    Every message is written to be shown to (or acted on by) a human, not
    just logged -- see the individual raise sites below.
    """


def build_requirements(payload: dict) -> TripRequirements:
    """Parse and validate a raw trip ask into a `TripRequirements`.

    Raises `RequirementsError` for anything structurally wrong (see the
    module docstring). Everything else normalizes, falling back to a
    documented default rather than raising.
    """
    if not isinstance(payload, dict):
        raise RequirementsError("payload must be a dict of trip fields")

    area = _build_area(payload.get("area"))
    start_date, end_date, num_days = _build_dates(
        payload.get("start_date"), payload.get("end_date"))
    day_windows = _build_day_windows(payload.get("day_windows"), num_days)
    day_locations = _build_day_locations(payload.get("day_locations"), num_days)
    day_place_ids = _build_day_place_ids(payload.get("day_place_ids"), num_days)
    day_themes = _build_day_themes(payload.get("day_themes"), num_days)
    must_see_ids, avoid_ids = _build_must_see_avoid(
        payload.get("must_see_ids"), payload.get("avoid_ids"))

    return TripRequirements(
        area=area,
        start_date=start_date,
        end_date=end_date,
        day_windows=day_windows,
        start_location=_build_location(payload.get("start_location")),
        end_location=_build_location(payload.get("end_location")),
        day_locations=day_locations,
        day_place_ids=day_place_ids,
        day_themes=day_themes,
        pace=_normalize_enum(payload.get("pace"), _PACE_VALUES, _DEFAULT_PACE),
        travel_mode=_build_travel_mode(payload.get("travel_mode")),
        budget_level=_normalize_enum(
            payload.get("budget_level"), _BUDGET_LEVEL_VALUES, _DEFAULT_BUDGET_LEVEL),
        interests=_normalize_string_list(payload.get("interests")),
        party=_build_party(payload.get("party")),
        mobility_needs=_normalize_string_list(payload.get("mobility_needs")),
        dietary_needs=_normalize_string_list(payload.get("dietary_needs")),
        must_see_ids=must_see_ids,
        avoid_ids=avoid_ids,
        include_meals=bool(payload.get("include_meals", True)),
        free_time_ratio=_clamp(
            _to_float(payload.get("free_time_ratio"), 0.0),
            _FREE_TIME_RATIO_MIN, _FREE_TIME_RATIO_MAX),
        extra_buffer_minutes=int(_clamp(
            _to_float(payload.get("extra_buffer_minutes"), 0),
            _EXTRA_BUFFER_MIN, _EXTRA_BUFFER_MAX)),
        respect_order=bool(payload.get("respect_order", False)),
        mode=_normalize_enum(payload.get("mode"), _MODE_VALUES, _DEFAULT_MODE),
        fill_strategy=_normalize_enum(
            payload.get("fill_strategy"), _FILL_STRATEGY_VALUES, _DEFAULT_FILL_STRATEGY),
    )


# --------------------------------------------------------------------------
# area
# --------------------------------------------------------------------------

def _build_area(raw: object) -> Area:
    if not isinstance(raw, dict):
        raise RequirementsError(
            "area is required and must be an object with name/osm_type/osm_id/bbox")

    missing = [key for key in ("name", "osm_type", "osm_id", "bbox") if key not in raw]
    if missing:
        raise RequirementsError(
            f"area is missing required field(s): {', '.join(missing)}")

    bbox = raw["bbox"]
    if not isinstance(bbox, (list, tuple)) or len(bbox) != 4:
        raise RequirementsError(
            "area.bbox must be a 4-element (south, north, west, east) sequence")
    try:
        bbox_tuple = tuple(float(v) for v in bbox)
    except (TypeError, ValueError):
        raise RequirementsError("area.bbox values must all be numbers") from None

    try:
        osm_id = int(raw["osm_id"])
    except (TypeError, ValueError):
        raise RequirementsError("area.osm_id must be an integer") from None

    name = raw["name"]
    osm_type = raw["osm_type"]
    if not isinstance(name, str) or not name.strip():
        raise RequirementsError("area.name must be a non-empty string")
    if not isinstance(osm_type, str) or not osm_type.strip():
        raise RequirementsError("area.osm_type must be a non-empty string")

    return Area(name=name, osm_type=osm_type, osm_id=osm_id, bbox=bbox_tuple,
                centre=_build_area_centre(raw))


def _build_area_centre(raw: dict) -> tuple[float, float] | None:
    """The area's optional lat/lon, or None.

    Unlike the four required keys this never raises: a missing or malformed
    centre costs the trip its best starting point, not the trip itself, since
    plan.py can still fall back to the bbox.
    """
    lat, lon = raw.get("lat"), raw.get("lon")
    if not (_is_valid_lat(lat) and _is_valid_lon(lon)):
        return None
    return (float(lat), float(lon))


# --------------------------------------------------------------------------
# dates
# --------------------------------------------------------------------------

def _parse_iso_date(value: object, field_name: str) -> date:
    if not isinstance(value, str) or not value:
        raise RequirementsError(f"{field_name} is required and must be an ISO date (YYYY-MM-DD)")
    try:
        return datetime.strptime(value, "%Y-%m-%d").date()
    except ValueError:
        raise RequirementsError(
            f"{field_name} must be an ISO date (YYYY-MM-DD), got {value!r}") from None


def _build_dates(raw_start: object, raw_end: object) -> tuple[str, str, int]:
    start = _parse_iso_date(raw_start, "start_date")
    end = _parse_iso_date(raw_end, "end_date")

    if end < start:
        raise RequirementsError(
            f"end_date ({end.isoformat()}) is before start_date ({start.isoformat()})")

    num_days = (end - start).days + 1
    if num_days > MAX_TRIP_DAYS:
        raise RequirementsError(
            f"trip spans {num_days} days, which is longer than the {MAX_TRIP_DAYS}-day "
            "limit this planner supports")

    return start.isoformat(), end.isoformat(), num_days


# --------------------------------------------------------------------------
# day_windows
# --------------------------------------------------------------------------

def _parse_hhmm_strict(value: object) -> int:
    """Parse "HH:MM" into minutes-of-day, raising on anything malformed.

    Unlike hours.py's lenient `_parse_hhmm` (which reads a bad hours string
    off a place record as "unknown" rather than fail an entire build), a
    day_window comes straight from the traveller's own request -- a
    malformed one means the request itself is broken and should be rejected
    with a message they can fix, not silently ignored.
    """
    if not isinstance(value, str):
        raise RequirementsError(f"day_windows entries must be \"HH:MM\" strings, got {value!r}")
    parts = value.split(":")
    if len(parts) != 2:
        raise RequirementsError(f"day_windows entries must be \"HH:MM\" strings, got {value!r}")
    try:
        hour, minute = int(parts[0]), int(parts[1])
    except ValueError:
        raise RequirementsError(f"day_windows entries must be \"HH:MM\" strings, got {value!r}") from None
    if not (0 <= hour <= 23 and 0 <= minute <= 59):
        raise RequirementsError(f"day_windows entries must be \"HH:MM\" strings, got {value!r}")
    return hour * 60 + minute


def _build_day_windows(raw: object, num_days: int) -> list[tuple[str, str]]:
    if raw is None:
        raw = []
    if not isinstance(raw, list):
        raise RequirementsError("day_windows must be a list of [start_hhmm, end_hhmm] pairs")

    windows: list[tuple[str, str]] = []
    for entry in raw:
        if not isinstance(entry, (list, tuple)) or len(entry) != 2:
            raise RequirementsError(
                "each day_windows entry must be a [start_hhmm, end_hhmm] pair")
        start_raw, end_raw = entry
        start_minutes = _parse_hhmm_strict(start_raw)
        end_minutes = _parse_hhmm_strict(end_raw)
        if end_minutes <= start_minutes:
            raise RequirementsError(
                f"day_windows entry end ({end_raw}) must be after start ({start_raw})")
        windows.append((start_raw, end_raw))

    # Fewer windows than trip days: pad the remainder with the default
    # rather than raising, since a partially-specified schedule is still a
    # usable one -- the traveller just didn't have an opinion on later days.
    while len(windows) < num_days:
        windows.append(_DEFAULT_DAY_WINDOW)

    return windows


# --------------------------------------------------------------------------
# day_locations -- per-day start/end override, parallel to day_windows
# --------------------------------------------------------------------------

def _is_finite_number(value: object) -> bool:
    if isinstance(value, bool):  # bool is a subclass of int -- reject explicitly
        return False
    if not isinstance(value, (int, float)):
        return False
    try:
        return math.isfinite(value)
    except OverflowError:  # a JSON integer too large for a float is not a coordinate
        return False


def _is_valid_lat(value: object) -> bool:
    return _is_finite_number(value) and -90.0 <= float(value) <= 90.0


def _is_valid_lon(value: object) -> bool:
    return _is_finite_number(value) and -180.0 <= float(value) <= 180.0


def _build_day_location_point(raw: object, day_index: int, side: str) -> dict:
    """Validate one "start" or "end" entry inside a day_locations override.

    Unlike the whole-trip start_location/end_location (a loose passthrough
    dict -- see _build_location -- because plan.py already has a documented
    fallback for a missing or malformed one), a per-day override is an
    explicit instruction for THIS day. A malformed one is the caller's
    mistake, not something to silently drop -- see the module docstring's
    "structural problems raise" philosophy -- so bad coordinates here raise
    RequirementsError with a message naming exactly which day and side is
    wrong, rather than quietly falling back and leaving the traveller
    wondering why day 3 didn't start where they said.
    """
    if not isinstance(raw, dict):
        raise RequirementsError(
            f"day_locations[{day_index}].{side} must be an object with lat/lon")
    lat, lon = raw.get("lat"), raw.get("lon")
    if not _is_valid_lat(lat) or not _is_valid_lon(lon):
        raise RequirementsError(
            f"day_locations[{day_index}].{side} has invalid coordinates "
            f"(lat={lat!r}, lon={lon!r}) -- lat must be -90..90 and lon -180..180")

    point: dict = {"lat": float(lat), "lon": float(lon)}
    name = raw.get("name")
    if isinstance(name, str) and name.strip():
        point["name"] = name
    return point


def _build_day_locations(raw: object, num_days: int) -> list[dict | None]:
    if raw is None:
        # The common case: no caller today sends this key at all -- every
        # day gets no override, so plan.py falls back to the whole-trip
        # start_location/end_location convention exactly as it does today.
        return [None] * num_days
    if not isinstance(raw, list):
        raise RequirementsError(
            "day_locations must be a list of per-day {\"start\": ..., \"end\": ...} overrides")

    entries: list[dict | None] = []
    for day_index, entry in enumerate(raw):
        if entry is None:
            entries.append(None)
            continue
        if not isinstance(entry, dict):
            raise RequirementsError(
                f"day_locations[{day_index}] must be an object with optional "
                "\"start\"/\"end\" keys, or null for no override")

        normalized: dict = {}
        for side in ("start", "end"):
            if side not in entry or entry[side] is None:
                continue  # this side isn't overridden -- plan.py falls back for it
            normalized[side] = _build_day_location_point(entry[side], day_index, side)
        entries.append(normalized or None)

    # Fewer entries than trip days: pad the remainder with "no override",
    # same reasoning as _build_day_windows's own padding -- a partially
    # specified schedule is still usable.
    while len(entries) < num_days:
        entries.append(None)

    return entries


def _build_day_place_ids(raw: object, num_days: int) -> list[list[int]]:
    """An edited trip's per-day place ids (see TripRequirements.day_place_ids).

    The list and each day's list are structural, so a wrong type raises like
    day_locations does. What is inside a day is not worth refusing a trip over:
    an entry that is not an integer id is skipped, and an id already placed on
    an earlier day keeps that day -- a place is visited once.
    """
    if raw is None:
        return [[] for _ in range(num_days)]
    if not isinstance(raw, list):
        raise RequirementsError("day_place_ids must be a list of per-day lists of place ids")

    seen: set[int] = set()
    days: list[list[int]] = []
    for day_index, entry in enumerate(raw):
        if not isinstance(entry, list):
            raise RequirementsError(f"day_place_ids[{day_index}] must be a list of place ids")
        ids: list[int] = []
        for value in entry:
            # bool is an int subclass; a negative id is a discovered place.
            if isinstance(value, bool) or not isinstance(value, int) or value in seen:
                continue
            seen.add(value)
            ids.append(value)
        days.append(ids)

    while len(days) < num_days:
        days.append([])
    return days


def _build_day_themes(raw: object, num_days: int) -> list[str | None]:
    """Per-day themes to carry through an edit. Never raises: a caption that
    cannot be used is simply no caption. Accepts exactly what composer.py
    keeps -- any non-blank string -- so an edit shows what the build showed."""
    themes: list[str | None] = []
    if isinstance(raw, list):
        for value in raw:
            text = value.strip() if isinstance(value, str) else ""
            themes.append(text or None)
    while len(themes) < num_days:
        themes.append(None)
    return themes


# --------------------------------------------------------------------------
# start/end location, party -- shallow passthrough dicts
# --------------------------------------------------------------------------

def _build_location(raw: object) -> dict:
    if isinstance(raw, dict):
        return dict(raw)
    return {}


def _build_party(raw: object) -> dict:
    if isinstance(raw, dict):
        return dict(raw)
    return {}


# --------------------------------------------------------------------------
# enum fields with a documented fallback (never raise)
# --------------------------------------------------------------------------

def _normalize_enum(raw: object, allowed: set[str], default: str) -> str:
    if isinstance(raw, str):
        lowered = raw.strip().lower()
        if lowered in allowed:
            return lowered
    return default


# --------------------------------------------------------------------------
# travel_mode (refused when unrecognised, never guessed)
# --------------------------------------------------------------------------

def _build_travel_mode(raw: object) -> str:
    """The canonical travel mode for `raw`, or a RequirementsError.

    Absent (None) means the caller made no choice, and driving is the
    documented default. Anything else must be a mode in TRAVEL_MODES or an
    alias an older app sends: "Public transit" once arrived as "bus", fell
    back to driving here, and the traveller got a driving plan with no hint
    that their choice had been lost.
    """
    if raw is None:
        return _DEFAULT_TRAVEL_MODE
    if isinstance(raw, str):
        lowered = raw.strip().lower()
        lowered = _TRAVEL_MODE_ALIASES.get(lowered, lowered)
        if lowered in TRAVEL_MODES:
            return lowered
    raise RequirementsError(
        f"travel_mode {repr(raw)[:40]} is not one this planner knows; "
        f"use one of: {', '.join(TRAVEL_MODES)}")


# --------------------------------------------------------------------------
# interests / mobility_needs / dietary_needs
# --------------------------------------------------------------------------

def _normalize_string_list(raw: object) -> list[str]:
    if not isinstance(raw, list):
        return []
    seen: set[str] = set()
    result: list[str] = []
    for item in raw:
        if not isinstance(item, str):
            continue  # a stray non-string must not fail the whole request
        cleaned = item.strip().lower()
        if not cleaned or cleaned in seen:
            continue
        seen.add(cleaned)
        result.append(cleaned)
    return result


# --------------------------------------------------------------------------
# must_see_ids / avoid_ids
# --------------------------------------------------------------------------

def _normalize_id_list(raw: object) -> list[int]:
    if not isinstance(raw, list):
        return []
    seen: set[int] = set()
    result: list[int] = []
    for item in raw:
        try:
            value = int(item)
        except (TypeError, ValueError):
            continue  # not id-shaped -- drop rather than fail the whole request
        if value in seen:
            continue
        seen.add(value)
        result.append(value)
    return result


def _build_must_see_avoid(raw_must_see: object, raw_avoid: object) -> tuple[list[int], list[int]]:
    must_see_ids = _normalize_id_list(raw_must_see)
    avoid_ids = _normalize_id_list(raw_avoid)

    # An id in both lists is a genuine contradiction in what the traveller
    # asked for, not something we can silently resolve -- picking a winner
    # would quietly ignore an explicit instruction either way.
    conflicts = sorted(set(must_see_ids) & set(avoid_ids))
    if conflicts:
        ids = ", ".join(str(i) for i in conflicts)
        raise RequirementsError(
            f"place id(s) {ids} appear in both must_see_ids and avoid_ids -- "
            "that's a contradiction the traveller needs to resolve")

    return must_see_ids, avoid_ids


# --------------------------------------------------------------------------
# numeric clamping helpers
# --------------------------------------------------------------------------

def _to_float(raw: object, default: float) -> float:
    if raw is None:
        return default
    try:
        return float(raw)
    except (TypeError, ValueError):
        return default  # malformed numeric input reads as "not provided"


def _clamp(value: float, low: float, high: float) -> float:
    return max(low, min(high, value))
