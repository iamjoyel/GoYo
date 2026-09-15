"""The app home feed's highlights carry their spot's rating and subtitle.

The Home carousel shows a star rating and a short line under each highlight's
title. A highlight only stores a title, an image and the spot it points at,
so the feed reads both from that spot: its rating only once someone has
actually rated it, and its admin subcategory (or first category) as the
subtitle. Nothing is invented for a highlight that points at no spot.

Same DB hazard as test_place_hours_api.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import itertools
import os
import sys

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_app_home.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)
_seq = itertools.count(1)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _place(db, *, rating=0.0, num_ratings=0, subcategory=None, categories=()):
    n = next(_seq)
    place = main.Place(
        latitude=40.0 + n * 0.01,
        longitude=10.0 + n * 0.01,
        place_name=f"Home Spot {n}",
        status="approved",
        rating=rating,
        num_ratings=num_ratings,
        subcategory=subcategory,
    )
    for name in categories:
        cat = db.query(main.Category).filter(main.Category.name == name).first()
        if cat is None:
            cat = main.Category(name=name, icon_name=name.lower())
            db.add(cat)
            db.flush()
        place.categories.append(cat)
    db.add(place)
    db.flush()
    return place


def _highlight(db, title, place=None):
    hl = main.Highlight(title=title, active=True, image_url="/uploads/h.jpg",
                        place_id=place.id if place else None)
    db.add(hl)
    db.flush()
    return hl


def _seed():
    db = main.SessionLocal()
    try:
        db.query(main.Highlight).delete()
        rated = _place(db, rating=4.8, num_ratings=12, categories=("Beach",))
        described = _place(db, rating=4.5, num_ratings=3,
                           subcategory="Island paradise", categories=("Beach",))
        unrated = _place(db, rating=0.0, num_ratings=0, categories=("Castle",))
        _highlight(db, "Rated beach", rated)
        _highlight(db, "Described", described)
        _highlight(db, "Unrated castle", unrated)
        _highlight(db, "Unlinked")
        db.commit()
    finally:
        db.close()


def _highlights_by_title():
    res = client.get("/api/app/home")
    assert res.status_code == 200
    return {h["title"]: h for h in res.json()["highlights"]}


def test_a_highlight_carries_its_spots_rating_and_category():
    _seed()
    hl = _highlights_by_title()["Rated beach"]
    assert hl["rating"] == 4.8
    assert hl["subtitle"] == "Beach"
    # The fields the app already reads are unchanged.
    for key in ("id", "title", "image_url", "place_id", "active"):
        assert key in hl


def test_the_admin_subcategory_wins_over_the_category_name():
    _seed()
    assert _highlights_by_title()["Described"]["subtitle"] == "Island paradise"


def test_an_unrated_spot_shows_no_stars():
    _seed()
    hl = _highlights_by_title()["Unrated castle"]
    assert hl["rating"] is None
    assert hl["subtitle"] == "Castle"


def test_a_highlight_with_no_spot_invents_nothing():
    _seed()
    hl = _highlights_by_title()["Unlinked"]
    assert hl["rating"] is None
    assert hl["subtitle"] is None
    assert hl["place_id"] is None
