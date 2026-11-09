"""GoYo itinerary planner — a staged pipeline.

Building a trip plan is broken into discrete, independently testable stages
rather than one large function. Each stage takes the previous stage's output
and the shared `TripRequirements`, and returns the next type in the chain
(see `itinerary/types.py`):

    1. requirements — parse/normalize the raw trip ask into TripRequirements.
    2. discovery     — pull candidate places for the trip's Area.
    3. enrichment    — attach hours, ratings, weather suitability, etc.
    4. filtering     — drop candidates that fail hard constraints (never open,
                        cost, distance). Mobility and dietary needs are
                        NOT filters: GoYo's places record no access or diet
                        data, so needs.py flags them, and scheduling applies
                        them where there is data (walk lengths, OSM meal tags).
    5. scoring       — rank surviving candidates against interests/pace.
    6. routing       — work out travel times/distances between candidates.
    7. scheduling    — lay scored, routed candidates onto day Legs.
    8. validation    — check the resulting Plan for conflicts (overlaps,
                        closed hours, impossible travel times).
    9. repair        — patch validation failures where possible, and record
                        what couldn't be fixed.

This package is deliberately kept out of main.py (8,000+ lines and growing)
so each stage — and the pipeline as a whole — can be unit-tested without
booting FastAPI or touching the database. Nothing in here may import from
main.py or any third-party package; see the module docstring in types.py.
"""

from __future__ import annotations

from .types import (
    Area,
    Candidate,
    Day,
    Leg,
    Plan,
    ScoredCandidate,
    TripRequirements,
)

__all__ = [
    "Area",
    "Candidate",
    "Day",
    "Leg",
    "Plan",
    "ScoredCandidate",
    "TripRequirements",
]
