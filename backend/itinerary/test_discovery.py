"""Spec for itinerary/discovery.py -- candidate eligibility (Task C2, RED).

This module does not implement anything; it is the executable spec that
itinerary/discovery.py must satisfy. It is written and run BEFORE
discovery.py exists, so collecting it currently fails on import -- that
failure is the expected "RED" state of this task.

--------------------------------------------------------------------------
Spec: itinerary/discovery.py must expose

    discover(place_rows, requirements, is_inside)
        -> tuple[list[Candidate], list[dict]]

    place_rows: list of PLAIN DICTS (never ORM objects -- main.py adapts
        the database rows before calling in), each shaped:
            {"id": int, "name": str, "lat": float, "lon": float,
             "categories": [str], "rating": float | None,
             "num_ratings": int, "is_paid": bool, "status": str}

    requirements: a TripRequirements (itinerary/types.py), consulted for
        `must_see_ids` and `avoid_ids`.

    is_inside: an injected `(lat, lon) -> bool` callable, or None to mean
        "no boundary filter at all" -- the real Nominatim-polygon test
        lives in main.py and this package may not import it.

    Returns (candidates, excluded) where:
        - candidates is a list of itinerary.types.Candidate.
        - excluded is a list of {"place_id": int, "reason": str} -- one
          entry per input id that did NOT become a candidate, with a
          human-readable reason. No drop is ever silent.

    Selection rules:
        - Only status == "approved" places are eligible; anything else is
          excluded with a reason.
        - Places outside the area (per is_inside) are excluded with a
          reason, UNLESS the place is a must-see (see below).
        - Anything in requirements.avoid_ids is excluded, even if it would
          otherwise be perfect (approved, inside, must-see) -- avoid wins
          over everything.
        - Everything in requirements.must_see_ids is included if it is
          approved and not avoided, even when outside the area boundary.
          Such a candidate is marked so a later stage can warn about the
          detour: `candidate.outside_area is True`.
          A must-see that is NOT approved is excluded like any other
          place, with a reason that says so explicitly (not silently
          dropped).
        - Rows with missing/non-numeric coordinates are excluded with a
          reason instead of crashing.
        - Duplicate ids in the input collapse to a single outcome (one
          candidate, or one excluded entry) -- never double-counted.
        - Discovery does not score, rank, sort, attach hours/weather, or
          truncate -- only eligibility is decided here.

    Invariant asserted throughout: every unique input id ends up in
    exactly one of the two output lists.
        len(candidates) + len(excluded) == number of unique ids in
        place_rows.
--------------------------------------------------------------------------
"""

import math

import pytest

# This import is the RED failure: itinerary/discovery.py does not exist yet.
from itinerary.discovery import discover
from itinerary.types import Area, Candidate, TripRequirements


def _area():
    return Area(name="Testville", osm_type="relation", osm_id=1, bbox=(0.0, 1.0, 0.0, 1.0))


def _requirements(**overrides):
    base = dict(
        area=_area(),
        start_date="2026-07-01",
        end_date="2026-07-03",
        must_see_ids=[],
        avoid_ids=[],
    )
    base.update(overrides)
    return TripRequirements(**base)


def _row(**overrides):
    # A row that is, by default, a perfectly eligible approved place --
    # each test overrides only the field(s) it cares about.
    base = dict(
        id=1,
        name="Test Place",
        lat=10.0,
        lon=20.0,
        categories=["museum"],
        rating=4.5,
        num_ratings=100,
        is_paid=False,
        status="approved",
    )
    base.update(overrides)
    return base


def _always_inside(lat, lon):
    return True


def _always_outside(lat, lon):
    return False


def _ids(entries):
    return {e["place_id"] if isinstance(e, dict) else e.place_id for e in entries}


def test_only_approved_places_become_candidates():
    rows = [
        _row(id=1, status="approved"),
        _row(id=2, status="pending"),
        _row(id=3, status="rejected"),
    ]
    candidates, excluded = discover(rows, _requirements(), _always_inside)

    assert _ids(candidates) == {1}
    assert _ids(excluded) == {2, 3}
    assert all(e["reason"] for e in excluded)
    assert len(candidates) + len(excluded) == 3


def test_boundary_exclusion_drops_places_outside_the_area():
    rows = [_row(id=1, lat=10.0), _row(id=2, lat=50.0)]

    def inside(lat, lon):
        return lat < 30  # place 1 is inside, place 2 is not

    candidates, excluded = discover(rows, _requirements(), inside)

    assert _ids(candidates) == {1}
    assert _ids(excluded) == {2}
    assert "outside" in excluded[0]["reason"].lower()
    assert len(candidates) + len(excluded) == 2


def test_is_inside_none_means_no_boundary_filter():
    # Coordinates that would fail any real polygon test -- with is_inside
    # None, the boundary check must simply not apply.
    rows = [_row(id=1, lat=999.0, lon=999.0)]

    candidates, excluded = discover(rows, _requirements(), None)

    assert _ids(candidates) == {1}
    assert excluded == []


def test_avoid_wins_over_everything_including_must_see():
    rows = [_row(id=1, status="approved", lat=10.0)]
    reqs = _requirements(must_see_ids=[1], avoid_ids=[1])

    candidates, excluded = discover(rows, reqs, _always_inside)

    assert candidates == []
    assert _ids(excluded) == {1}
    assert "avoid" in excluded[0]["reason"].lower()
    assert len(candidates) + len(excluded) == 1


def test_must_see_included_from_outside_the_area_and_marked():
    rows = [_row(id=1, status="approved")]
    reqs = _requirements(must_see_ids=[1])

    candidates, excluded = discover(rows, reqs, _always_outside)

    assert excluded == []
    assert len(candidates) == 1
    candidate = candidates[0]
    assert isinstance(candidate, Candidate)
    assert candidate.place_id == 1
    # Marked so a later stage can warn about the detour -- see module
    # docstring above for why this isn't a formal Candidate field.
    assert candidate.outside_area is True


def test_must_see_inside_the_area_is_not_marked_as_a_detour():
    rows = [_row(id=1, status="approved")]
    reqs = _requirements(must_see_ids=[1])

    candidates, excluded = discover(rows, reqs, _always_inside)

    assert excluded == []
    assert len(candidates) == 1
    assert candidates[0].outside_area is False


def test_not_approved_must_see_is_excluded_with_a_clear_reason():
    rows = [_row(id=1, status="pending")]
    reqs = _requirements(must_see_ids=[1])

    candidates, excluded = discover(rows, reqs, _always_inside)

    assert candidates == []
    assert _ids(excluded) == {1}
    reason = excluded[0]["reason"].lower()
    assert "must-see" in reason
    assert "approv" in reason  # "not approved" / "awaiting approval" etc.
    assert len(candidates) + len(excluded) == 1


def test_bad_coordinates_are_excluded_not_crashed():
    rows = [
        _row(id=1, lat=None, lon=20.0),
        _row(id=2, lat="not-a-number", lon=20.0),
        _row(id=3, lat=float("nan"), lon=20.0),
        _row(id=4, lat=10.0, lon=None),
    ]

    candidates, excluded = discover(rows, _requirements(), _always_inside)

    assert candidates == []
    assert _ids(excluded) == {1, 2, 3, 4}
    assert all("coordinate" in e["reason"].lower() for e in excluded)
    assert len(candidates) + len(excluded) == 4


def test_duplicate_ids_collapse_to_one_candidate():
    rows = [_row(id=1), _row(id=1), _row(id=1)]

    candidates, excluded = discover(rows, _requirements(), _always_inside)

    assert len(candidates) == 1
    assert excluded == []


def test_duplicate_ids_among_excluded_rows_also_collapse():
    rows = [_row(id=1, status="pending"), _row(id=1, status="pending")]

    candidates, excluded = discover(rows, _requirements(), _always_inside)

    assert candidates == []
    assert len(excluded) == 1


def test_excluded_list_explains_every_drop_no_silent_losses():
    # A mixed batch exercising every exclusion path plus a duplicate, to
    # pin the overall accounting invariant, not just per-rule behaviour.
    rows = [
        _row(id=1, status="approved", lat=10.0),          # kept
        _row(id=2, status="pending", lat=10.0),            # not approved
        _row(id=3, status="approved", lat=999.0),           # outside area
        _row(id=4, status="approved", lat=10.0),             # avoided
        _row(id=5, status="approved", lat=None),            # bad coordinates
        _row(id=6, status="approved", lat=10.0),            # duplicate of id 6
        _row(id=6, status="approved", lat=10.0),
    ]

    def inside(lat, lon):
        return lat is not None and lat < 30

    reqs = _requirements(avoid_ids=[4])
    candidates, excluded = discover(rows, reqs, inside)

    unique_ids = {row["id"] for row in rows}
    assert len(candidates) + len(excluded) == len(unique_ids)
    assert all(e.get("reason") for e in excluded)
    assert _ids(candidates) == {1, 6}
    assert _ids(excluded) == {2, 3, 4, 5}
