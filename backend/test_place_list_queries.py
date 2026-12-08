"""A list of places costs the same number of database queries however long it is.

`Place.categories` is loaded on first use, so a list that reads it without asking
for it up front sends one query per place: 378 for the 377 live spots, about two
seconds. Each test asks for the same list before and after ten more places exist.

Same DB hazard as test_place_hours_api.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import itertools
import os
import sys
import threading
import uuid

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_place_list_queries.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi import Response  # noqa: E402
from sqlalchemy import event  # noqa: E402

_RUN = uuid.uuid4().hex[:8]
_seq = itertools.count(1)
# A corner of the South Atlantic no other test file puts places in.
_BOX = (-40.5, -39.5, -20.5, -19.5)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _categories(db, n=3):
    cats = []
    for k in range(n):
        name = f"Q{_RUN} {k}"
        cat = db.query(main.Category).filter(main.Category.name == name).first()
        if cat is None:
            cat = main.Category(name=name, icon_name="x", default_spending_minutes=30)
            db.add(cat)
            db.flush()
        cats.append(cat)
    return cats


def _add_places(count, status="approved", created_by=None):
    with main.SessionLocal() as db:
        cats = _categories(db)
        for _ in range(count):
            n = next(_seq)
            db.add(main.Place(
                latitude=-40.0 + n * 0.0001, longitude=-20.0, place_name=f"Q {n}",
                status=status, created_by=created_by, rating=4.0, num_ratings=2,
                categories=list(reversed(cats))))     # saved in the "wrong" order
        db.commit()
    main._invalidate_places_cache()


def _queries(call):
    """SELECTs sent by `call`'s own thread (the maintenance thread has its own)."""
    me, seen = threading.get_ident(), []

    def note(conn, cursor, statement, *rest):
        if threading.get_ident() == me and statement.lstrip().upper().startswith("SELECT"):
            seen.append(statement)

    event.listen(main.engine, "before_cursor_execute", note)
    try:
        call()
    finally:
        event.remove(main.engine, "before_cursor_execute", note)
    return len(seen)


class _Request:
    headers = {}


def _signed_in(db):
    return main.get_app_places(_Request(), Response(), email=f"q{_RUN}@example.com",
                               limit=None, offset=0, db=db)


def _guest(db):
    main._invalidate_places_cache()
    return main._approved_places_body(db)


def _fuzzy_own_pending(db):
    return main.fuzzy_search_places(q="Q", email=f"q{_RUN}@example.com", limit=50, db=db)


def _in_bounds(db):
    s, n, w, e = _BOX
    return [main.PlaceSchema.from_orm(p) for p in main.places_in_bounds(s, n, w, e, db)]


def _admin(db):
    return [main.AdminPlaceSchema.from_orm(p) for p in main.get_admin_places(db)]


def _planner(db):
    return main._plan_place_rows(db, _BOX)


@pytest.mark.parametrize("read, status", [
    (_guest, "approved"),
    (_signed_in, "approved"),
    (_fuzzy_own_pending, "pending"),
    (_in_bounds, "approved"),
    (_admin, "approved"),
    (_planner, "approved"),
    (main.recompute_place_signals, "approved"),
])
def test_ten_more_places_cost_no_more_queries(read, status):
    owner = f"q{_RUN}@example.com" if status == "pending" else None

    def count():
        with main.SessionLocal() as db:
            return _queries(lambda: read(db))

    _add_places(2, status, owner)
    before = count()
    _add_places(10, status, owner)

    assert count() <= before + 1


def test_area_search_costs_no_more_queries(monkeypatch):
    monkeypatch.setattr(main, "_ration", lambda *a, **k: None)
    monkeypatch.setattr(main, "geocode_area_candidates", lambda q: [
        {"name": "Sea", "lat": -40.0, "lon": -20.0, "bbox": _BOX}])
    monkeypatch.setattr(main, "fetch_area_polygon", lambda t, i: None)

    def count():
        with main.SessionLocal() as db:
            return _queries(lambda: main.search_places_in_area(
                _Request(), location="sea", unit="km", db=db))

    _add_places(2)
    before = count()
    _add_places(10)

    assert count() <= before + 1


def test_categories_come_in_id_order_however_they_were_saved():
    """The Saved page shows a place's first category, so the order must not depend
    on how the list was loaded."""
    _add_places(1)
    with main.SessionLocal() as db:
        listed = [[c["id"] for c in p["categories"]] for p in _guest(db)
                  if p["place_name"].startswith("Q ")]
    with main.SessionLocal() as db:
        one = (db.query(main.Place).filter(main.Place.place_name.like("Q %")).first())
        alone = [c.id for c in one.categories]

    assert listed and all(ids == sorted(ids) and len(ids) == 3 for ids in listed)
    assert alone == sorted(alone)
