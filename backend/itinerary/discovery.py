"""Candidate discovery for the itinerary pipeline (Task C2, GREEN).

Discovery answers one question only: which places are even ELIGIBLE to be
considered for this trip? It does not score, rank, sort by quality, attach
hours or weather, or truncate the result -- every later stage (enrichment,
filtering, scoring, ...) owns its own slice of that work and assumes the
list it receives from here is already eligibility-clean.

`place_rows` are PLAIN DICTS, never ORM objects -- main.py is responsible
for turning `Place` rows (and whatever else it joins in) into this shape
before calling `discover`. That keeps this module -- like the rest of
itinerary/ -- free of any FastAPI/SQLAlchemy/Pydantic import, so it can be
unit-tested without booting the app (see itinerary/types.py's module
docstring).

`is_inside` is injected by the caller rather than imported here for the
same reason: the real area-boundary test lives in main.py and checks a
point against a Nominatim relation/way polygon (shapely geometry, cached
lookups, etc.) -- machinery this package must not depend on. Passing None
means "no boundary filter at all", which lets a caller that has already
pre-filtered place_rows to the area (or that doesn't want a boundary
check) skip it outright.
"""

from __future__ import annotations

import math
from typing import Callable

from .types import Candidate, TripRequirements


def _is_valid_coordinate(value: object) -> bool:
    """True for a real, finite number. Rejects None, strings, bools, NaN/inf.

    A bad coordinate must never blow up the whole itinerary build over one
    dirty row -- it reads as "excluded", the same way a garbled hours
    string reads as "unknown" in itinerary/hours.py.
    """
    if isinstance(value, bool):  # bool is a subclass of int -- reject explicitly
        return False
    if not isinstance(value, (int, float)):
        return False
    return math.isfinite(value)


def discover(
    place_rows: list[dict],
    requirements: TripRequirements,
    is_inside: Callable[[float, float], bool] | None,
) -> tuple[list[Candidate], list[dict]]:
    """Split `place_rows` into eligible Candidates and explained exclusions.

    Precedence of the exclusion rules (each id gets exactly one outcome):
        1. avoid_ids     -- wins over everything, even a must-see.
        2. bad coordinates -- can't place the point anywhere, must-see or not.
        3. not approved  -- unreviewed content never ships to travellers;
                             the reason calls out must-see places by name so
                             the traveller is told, not silently ignored.
        4. outside the area -- unless the place is a must-see, in which case
                             it is included anyway and marked so a later
                             stage can warn about the detour.

    Duplicate ids in `place_rows` collapse to a single outcome: only the
    first occurrence of an id is evaluated, later ones are skipped.
    """
    candidates: list[Candidate] = []
    excluded: list[dict] = []
    seen_ids: set = set()

    must_see = set(requirements.must_see_ids)
    avoid = set(requirements.avoid_ids)

    for row in place_rows:
        place_id = row.get("id")
        if place_id in seen_ids:
            continue  # duplicate row for an id already resolved -- collapse
        seen_ids.add(place_id)

        is_must_see = place_id in must_see

        if place_id in avoid:
            excluded.append({
                "place_id": place_id,
                "reason": "excluded: on the traveller's avoid list",
            })
            continue

        lat, lon = row.get("lat"), row.get("lon")
        if not (_is_valid_coordinate(lat) and _is_valid_coordinate(lon)):
            excluded.append({
                "place_id": place_id,
                "reason": "excluded: missing or non-numeric coordinates",
            })
            continue

        status = row.get("status")
        if status != "approved":
            if is_must_see:
                # Must-see places are never silently dropped -- the
                # traveller explicitly pinned this one, so the reason says
                # exactly why it couldn't be honoured.
                reason = f"excluded: must-see place is not approved (status={status!r})"
            else:
                reason = f"excluded: place is not approved (status={status!r})"
            excluded.append({"place_id": place_id, "reason": reason})
            continue

        inside = True if is_inside is None else bool(is_inside(lat, lon))

        if not inside and not is_must_see:
            excluded.append({
                "place_id": place_id,
                "reason": "excluded: outside the trip area boundary",
            })
            continue

        candidate = Candidate(
            place_id=place_id,
            name=row.get("name", ""),
            lat=float(lat),
            lon=float(lon),
            category_names=list(row.get("categories") or []),
            rating=row.get("rating"),
            num_ratings=row.get("num_ratings", 0) or 0,
            popularity=row.get("popularity"),
            place_visit_minutes=row.get("avg_visit_minutes"),
            is_paid=bool(row.get("is_paid", False)),
        )
        if is_must_see and not inside:
            # Dynamic attribute, deliberately NOT a field on the Candidate
            # dataclass in types.py -- this module may not modify types.py.
            # Downstream stages read it defensively:
            # to warn the traveller their pinned place adds a detour.
            candidate.outside_area = True

        candidates.append(candidate)

    return candidates, excluded
