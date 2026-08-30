"""Wiring the knowledge layer to the database and to Quick Build.

`knowledge/` is pure and knows nothing about SQLAlchemy; this module is the
only place the two meet. It owns three jobs:

  * a cache backed by `destination_knowledge`,
  * recording what matched (`place_external_sources`) and what did not
    (`place_import_candidates`),
  * handing Quick Build a candidate pool it already knows how to consume.

Every function here returns something usable when anything goes wrong. The
knowledge layer is an enhancement; Quick Build worked before it existed and
must keep working when it fails.
"""

from __future__ import annotations

import dataclasses
import json as pyjson
import logging
import os
import time
from datetime import datetime, timezone

from knowledge import collector, matching
from knowledge.scoring import online_importance_score
from knowledge.types import ExternalPlace

log = logging.getLogger("goyo.knowledge")

# A new candidate is only offered to Quick Build once somebody has approved it.
# The staging table exists precisely so unreviewed external data cannot become
# a stop on a real trip; set GOYO_KNOWLEDGE_USE_PENDING=1 to plan with pending
# candidates too, which is useful on a fresh database with few places.
_USE_PENDING = os.getenv("GOYO_KNOWLEDGE_USE_PENDING", "0").strip().lower() in (
    "1", "true", "yes", "on")

# Below this, a candidate is not worth showing anyone.
_MIN_CANDIDATE_CONFIDENCE = 0.35

# How many discovered places may join the pool for one trip.
#
# Unbounded, 160 Edinburgh candidates turned a 1.8-second plan into a
# 96-second one and pulled the day clusters out to Lasswade, ten kilometres
# from anything the traveller asked for -- k-means groups by position, so
# every outlying candidate drags a day towards it whether or not it is ever
# chosen. The best few dozen is what the pool is for; the rest are still
# discovered, still staged, and still there for a later trip or an admin.
_MAX_POOL_CANDIDATES = 40

# How far a discovered place may sit from the middle of GoYo's own places in
# this area before it stops being part of the same trip.
#
# Ranking alone could not fix this, because the damage happens in CLUSTERING:
# days are grouped by position, so a scatter of outlying candidates makes
# k-means build a day centred on them, and that day then picks the best of a
# bucket containing nothing else. A three-day Edinburgh trip came back as
# Barnbougle, Deep Sea World, Bavelaw, Melville, the Mining Museum and Roslin
# -- 146 km, with Edinburgh Castle and Holyrood nowhere on it -- and stayed
# that way after the ranking was corrected.
#
# The catalogue says where the trip is. Discovered places extend it there.
_MAX_CANDIDATE_KM = 8.0


def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


class DestinationCache:
    """`destination_knowledge` behind the two methods collector.collect wants."""

    def __init__(self, db, model):
        self._db = db
        self._model = model

    def get(self, key):
        row = self._db.query(self._model).filter(
            self._model.destination == key).first()
        if row is None or not row.places_json:
            return None
        places = [ExternalPlace(**p) for p in pyjson.loads(row.places_json)]
        stored_at = float(row.source_updated_at or 0)
        return places, stored_at

    def put(self, key, places):
        payload = pyjson.dumps([dataclasses.asdict(p) for p in places])
        row = self._db.query(self._model).filter(
            self._model.destination == key).first()
        if row is None:
            row = self._model(destination=key)
            self._db.add(row)
        row.places_json = payload
        row.source_updated_at = str(time.time())
        self._db.commit()


def enrich_candidate_pool(db, models, destination: str, bbox,
                          place_rows: list[dict]) -> dict:
    """Add what the open data knows to the places GoYo already has.

    Returns a report describing what happened, and -- the part that matters --
    `place_rows` extended with any approved candidates. On any failure the
    report says so and `place_rows` comes back untouched, which is exactly the
    behaviour Quick Build had before this layer existed.

    `models` carries the three ORM classes so this module needs no import from
    main.py, which imports it.
    """
    report = {"enabled": collector.is_enabled(), "online_places": 0,
              "matched": 0, "new_candidates": 0, "added_to_pool": 0}
    if not collector.is_enabled():
        return {**report, "place_rows": place_rows}

    try:
        cache = DestinationCache(db, models["DestinationKnowledge"])
        external = collector.collect(destination, bbox, cache=cache)
    except Exception:
        log.exception("destination knowledge collection failed")
        return {**report, "place_rows": place_rows}

    if not external:
        return {**report, "place_rows": place_rows}

    try:
        known = _known_external_ids(db, models["PlaceExternalSource"])
        matches = matching.match_all(external, place_rows, known)
        _record(db, models, matches, known)
        extra = _approved_candidate_rows(db, models, bbox, place_rows)
    except Exception:
        log.exception("destination knowledge matching failed")
        return {**report, "online_places": len(external),
                "place_rows": place_rows}

    matched = [m for m in matches if m.is_match]
    report.update({
        "online_places": len(external),
        "matched": len(matched),
        "new_candidates": len(matches) - len(matched),
        "added_to_pool": len(extra),
    })
    _attach_online_importance(place_rows, matched)
    return {**report, "place_rows": place_rows + extra}


def _known_external_ids(db, model) -> dict[str, int]:
    return {
        f"{row.source}:{row.external_id}": row.place_id
        for row in db.query(model).all()
        if row.place_id is not None
    }


def _attach_online_importance(place_rows: list[dict], matches) -> None:
    """Blend the online view into the row the engine will score.

    GoYo's own numbers are untouched -- `rating`, `popularity` and the rest
    stay exactly as the database has them, per the requirement that internal
    data stays authoritative. This adds `online_importance` and nothing else:
    scoring._prominence_factor reads it, strictly below a real measurement.

    A `blended_importance` was written here too and read by nothing. That is
    the third field in this codebase written into a payload no consumer ever
    looked at -- avg_visit_minutes and online_importance were the others --
    and each one sat there looking like plumbing until someone switched it on.
    Anything added here needs its reader added with it.
    """
    by_id = {row["id"]: row for row in place_rows}
    for match in matches:
        row = by_id.get(match.place_id)
        if row is None:
            continue
        row["online_importance"] = online_importance_score(match.external)


def _record(db, models, matches, known_external_ids) -> None:
    """Write the links and stage the newcomers. Never touches `places`.

    Two queries, whatever the size of the answer. This runs on EVERY quick
    build, not only on a cache miss, and it used to ask the database once per
    external place -- about 170 round trips to Supabase per plan, which was
    the bulk of what a "cached" 1.8-second build actually spent.

    `known_external_ids` is the dict the caller already built from every
    PlaceExternalSource row, so the link side needs no query of its own at
    all; only the staged candidates have to be read.
    """
    external_model = models["PlaceExternalSource"]
    candidate_model = models["PlaceImportCandidate"]
    now = _now_iso()
    touched = False

    # One read for everything already staged, instead of one per place.
    staged = {
        (row.source, row.external_id)
        for row in db.query(candidate_model).all()
    }

    for match in matches:
        external = match.external
        key = f"{external.source}:{external.external_id}"
        if match.is_match:
            if key not in known_external_ids:
                db.add(external_model(
                    place_id=match.place_id, source=external.source,
                    external_id=external.external_id,
                    source_url=external.source_url,
                    created_at=now, updated_at=now))
                # Claim it in the caller's dict too, so two sources naming the
                # same place in one pass cannot both insert it.
                known_external_ids[key] = match.place_id
                touched = True
            continue

        # A place with no coordinates cannot be visited, scheduled or routed,
        # so it is not a candidate for anything.
        if external.lat is None or external.lon is None:
            continue
        confidence = online_importance_score(external)
        if confidence < _MIN_CANDIDATE_CONFIDENCE:
            continue
        staged_key = (external.source, external.external_id)
        if staged_key in staged:
            continue
        db.add(candidate_model(
            place_name=external.name, latitude=external.lat,
            longitude=external.lon, description=external.description,
            category=external.category, source=external.source,
            external_id=external.external_id, source_url=external.source_url,
            confidence=confidence, status="pending", created_at=now))
        staged.add(staged_key)
        touched = True

    if touched:
        db.commit()


def _catalogue_centre(place_rows: list[dict]):
    """Where GoYo's own places in this area actually are."""
    points = [(r.get("lat"), r.get("lon")) for r in place_rows
              if r.get("lat") is not None and r.get("lon") is not None]
    if not points:
        return None
    return (sum(p[0] for p in points) / len(points),
            sum(p[1] for p in points) / len(points))


def _approved_candidate_rows(db, models, bbox, place_rows=None) -> list[dict]:
    """Approved candidates, shaped exactly like a row from `places`.

    Negative ids: these are not rows in `places` and must never be mistaken
    for one by anything downstream that writes back -- a saved place, a rating,
    a visit. The engine only ever reads an id, so a negative one routes,
    schedules and scores exactly like any other.
    """
    model = models["PlaceImportCandidate"]
    statuses = ["approved", "pending"] if _USE_PENDING else ["approved"]
    south, north, west, east = bbox
    rows = (db.query(model)
            .filter(model.status.in_(statuses),
                    model.latitude >= south, model.latitude <= north,
                    model.longitude >= west, model.longitude <= east)
            .order_by(model.confidence.desc())
            .all())

    centre = _catalogue_centre(place_rows or [])
    if centre is not None:
        rows = [
            row for row in rows
            if matching.haversine_km(centre[0], centre[1],
                                     row.latitude, row.longitude)
            <= _MAX_CANDIDATE_KM
        ]
    rows = rows[:_MAX_POOL_CANDIDATES]
    return [
        {
            "id": -abs(row.id),
            "name": row.place_name,
            "lat": row.latitude,
            "lon": row.longitude,
            "categories": [row.category] if row.category else [],
            # No invented numbers. The engine reads None as "not measured"
            # and falls back to its own category defaults, which is the
            # documented behaviour and the honest one.
            "rating": None,
            "num_ratings": 0,
            "popularity": None,
            "is_paid": False,
            "status": "approved",
            "online_importance": row.confidence,
            "from_import_candidate": True,
        }
        for row in rows
    ]
