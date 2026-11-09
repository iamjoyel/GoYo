"""Shared dataclasses for the itinerary pipeline.

Every stage in `itinerary/` (requirements, discovery, enrichment, filtering,
scoring, routing, scheduling, validation, repair) passes data forward using
only the types defined here. Keeping the vocabulary in one place — and free
of any framework import — is what lets each stage be unit-tested in
isolation, without booting FastAPI, SQLAlchemy or the rest of main.py.

Do NOT import from main.py or any third-party package in this module. If a
stage needs ORM objects or Pydantic schemas, it converts them into these
types at its boundary, not the other way around.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any


@dataclass
class Area:
    """A resolved geographic area (an OSM relation/way) that bounds discovery."""

    name: str
    osm_type: str
    osm_id: int
    # (south, north, west, east) — matches the order Nominatim/Overpass return.
    bbox: tuple[float, float, float, float]
    # (lat, lon) — the geocoder's own representative point for the area, when
    # the client sent one. Not derivable from the bbox: "City of Edinburgh"
    # spans Queensferry to the Pentlands, so its bbox midpoint sits in Colinton,
    # 5.75 km from the Grassmarket. None means only the bbox is known.
    centre: tuple[float, float] | None = None


@dataclass
class TripRequirements:
    """Normalized trip ask, after parsing but before any place is looked up."""

    area: Area
    start_date: str  # ISO date, e.g. "2026-07-01"
    end_date: str
    day_windows: list[tuple[str, str]] = field(default_factory=list)  # per-day (start_hhmm, end_hhmm)
    start_location: dict[str, Any] = field(default_factory=dict)  # name/lat/lon
    end_location: dict[str, Any] = field(default_factory=dict)  # name/lat/lon
    # Per-day start/end override, parallel to day_windows (index i is day
    # i's override). Each entry is either None (this day has no override --
    # plan.py falls back to the start_location/end_location convention
    # documented on plan.py's _resolve_day_locations) or a dict with
    # optional "start"/"end" keys, each shaped like start_location/
    # end_location above ({"name","lat","lon"}). A day may override just
    # one side -- e.g. {"end": {...}} keeps that day's start at the trip
    # default but sends it somewhere specific to finish (a hotel change).
    # requirements.build_requirements validates any coordinates given here;
    # a caller that omits the key entirely gets an empty list, and every
    # day falls back to the whole-trip convention exactly as before this
    # field existed.
    day_locations: list[dict[str, Any] | None] = field(default_factory=list)
    # An edited trip's own days, parallel to day_windows: day i's place ids in
    # visiting order. Only read under respect_order, where it IS the day
    # assignment. Without it the traveller's spots were re-sliced into
    # pace-sized chunks, so removing one spot slid the first spot of every
    # later day onto the day before -- across town from its own cluster -- and
    # it was dropped for lack of time. Empty lists when the caller sent none.
    day_place_ids: list[list[int]] = field(default_factory=list)
    # The theme each day already carries ("Old Town"), parallel to day_windows,
    # so an edit keeps what the traveller was shown. None where there is none.
    day_themes: list[str | None] = field(default_factory=list)
    pace: str = "moderate"
    travel_mode: str = "driving"
    budget_level: str = "any"
    interests: list[str] = field(default_factory=list)
    party: dict[str, Any] = field(default_factory=dict)
    mobility_needs: list[str] = field(default_factory=list)
    dietary_needs: list[str] = field(default_factory=list)
    must_see_ids: list[int] = field(default_factory=list)
    avoid_ids: list[int] = field(default_factory=list)
    include_meals: bool = True
    free_time_ratio: float = 0.0
    extra_buffer_minutes: int = 0
    # When True, a traveller has dragged spots into their own order (e.g.
    # a drag-reorder in the app) and wants the CLOCK recalculated around
    # that order, not a new order chosen for them. requirements.must_see_ids
    # says which places and in what order, and day_place_ids (when sent)
    # which day each is on -- see plan.py's _order_preserving_day_buckets
    # for exactly how. Defaults to False so
    # every existing caller (which omits this) keeps today's scoring/
    # clustering/routing behaviour unchanged.
    respect_order: bool = False
    # Which way the trip was asked for. "guided" is the questionnaire, where
    # the traveller has stated interests and pinned must-sees. "quick" is the
    # one-tap build, where they have stated nothing -- which changes how the
    # candidates should be ranked (see scoring.py's quick-mode weights).
    mode: str = "guided"
    # What this traveller has been saving, blended with what they stated:
    # dimension -> 0..1 (see backend/preferences.py). Empty for a guest, and
    # empty must mean NEUTRAL -- a traveller with no history has to rank
    # exactly as they did before any of this existed.
    preference_scores: dict[str, float] = field(default_factory=dict)
    # What to do with a day's leftover time. "expand" spends it on the
    # places already chosen -- longer visits, a break, a proper meal, then
    # flexible time -- and never adds a location to fill a gap. "add_places"
    # is the explicit opt-in for travellers who would rather see more.
    fill_strategy: str = "expand"


@dataclass
class Candidate:
    """A place pulled from discovery, before scoring decides whether it fits."""

    place_id: int
    name: str
    lat: float
    lon: float
    category_names: list[str] = field(default_factory=list)
    rating: float | None = None
    num_ratings: int = 0
    # 0..1, how much attention this place gets relative to others in its area
    # (backend/place_signals.py). None until the sweep has run, and None must
    # read as "no measurement", never as "unpopular".
    popularity: float | None = None
    # How notable open data considers this place (knowledge/scoring.py). The
    # ONLY thing an external source is allowed to influence, and only where
    # GoYo has measured nothing itself -- see scoring._prominence_factor.
    online_importance: float | None = None
    is_paid: bool = False
    visit_minutes: int = 60
    hours: Any = None  # WeeklyHours, attached by enrichment
    # Weather suitability per ISO date, 0..1. Keyed by date because a place is
    # a good idea on a dry Tuesday and a poor one on a wet Wednesday, and which
    # day it lands on is not decided until routing — a single figure here would
    # have to be computed before anything knew which day it described.
    weather_by_date: dict[str, float] = field(default_factory=dict)
    # Set when a must-see was pinned from beyond the chosen area's boundary.
    # A traveller who explicitly asks for a place gets it, but the detour is
    # real and later stages warn about it — so this is a declared field rather
    # than an attribute stuck on at runtime, which nothing downstream could
    # discover without reading discovery.py.
    outside_area: bool = False


@dataclass
class ScoredCandidate:
    """A Candidate plus the scoring stage's verdict and its reasoning."""

    candidate: Candidate
    score: float
    reasons: list[str] = field(default_factory=list)


@dataclass
class Leg:
    """One scheduled segment of a day — a stay, a spot visit, a meal, travel between
    two points, or open/free time."""

    kind: str  # 'stay' | 'spot' | 'meal' | 'travel' | 'free'
    name: str
    lat: float
    lon: float
    arrival_hhmm: str
    departure_hhmm: str
    duration_minutes: int
    place_id: int | None = None
    reasons: list[str] = field(default_factory=list)
    buffers: dict[str, int] = field(default_factory=dict)
    note: str | None = None
    # Travel legs only: how far this hop covers. The figure was written into
    # `note` as prose and nowhere else, so the app's travel card had no number
    # to read and showed the duration alone. Same figure as the note, as a
    # number the client can format itself.
    distance_km: float | None = None
    # Travel legs only: the mode this hop was timed by. Usually the trip's own
    # travel_mode, but a walking trip with "no long walks" times a long hop
    # by transit instead (needs.py), and the app has to be able to tell.
    mode: str | None = None
    # The traveller's stated needs (needs.py) this leg's place is CONFIRMED to
    # meet by real data, and the ones it is not. A need in neither list does
    # not apply here. Empty when the traveller stated none -- and "not in
    # verified" never means "fine": unconfirmed is said out loud.
    verified_needs: list[str] = field(default_factory=list)
    unverified_needs: list[str] = field(default_factory=list)


@dataclass
class Day:
    """One calendar day of the plan: an ordered list of legs plus context."""

    day_index: int
    date: str  # ISO date
    legs: list[Leg] = field(default_factory=list)
    weather: Any | None = None
    warnings: list[str] = field(default_factory=list)
    # Where this day is -- "Old Town". Its own field and NOT a warning: the
    # app renders warnings in an amber card headed "Notes for Day 2", which
    # is exactly the wrong frame for a place name. An older client ignores
    # the key and simply shows an unnamed day.
    theme: str | None = None


@dataclass
class Plan:
    """The pipeline's final output, ready to hand back to main.py for persistence."""

    # v1 plans are the shape already sitting in the `saved_itineraries` table
    # (built by the legacy engine in main.py) and must keep rendering in the
    # app forever — so this pipeline stamps its output v2 rather than silently
    # reusing v1's shape. Callers branch on this field, never on guesswork.
    schema_version: int = 2
    days: list[Day] = field(default_factory=list)
    unscheduled: list[dict[str, Any]] = field(default_factory=list)  # {place_id, reason}
    repairs: list[str] = field(default_factory=list)
    summary: dict[str, Any] = field(default_factory=dict)
