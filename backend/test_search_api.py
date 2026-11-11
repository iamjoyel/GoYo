"""Fuzzy spot search and typo-tolerant area search.

`GET /api/app/places/fuzzy` ranks the spots a caller may see by
fuzzy_search.py, so Explore finds "Calton Hill" from "calton hlil". Area
searches (the wizard's area step, Quick Build, Explore's Enter) all go through
`geocode_area_candidates`, which is Nominatim -- and Nominatim answers nothing
for "edinbrugh". When it finds nothing, the backend now asks Photon, an OSM
geocoder with typo tolerance, and maps its answer onto the same candidate
shape, so polygons and the planner work unchanged.

No test here touches the network: Nominatim and Photon are stubbed at the one
function each that talks to them.

Same database hazard as the other API modules: in CI every module shares one
database, so names are unique per run and no test assumes it sees every spot.
"""
import itertools
import os
import sys
import uuid

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_search_api.db")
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

_RUN = uuid.uuid4().hex[:8]
_seq = itertools.count(1)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _fresh_guest_cache():
    main._invalidate_places_cache()
    yield
    main._invalidate_places_cache()


def _account():
    email = f"search_{_RUN}_{next(_seq)}@test.com"
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name=email.split("@")[0], email=email,
                         role="User", status="Active"))
        db.commit()
    finally:
        db.close()
    return email, {"Authorization": f"Bearer {main.create_session_token(email)}"}


def _spot(name, rating=4.0, num_ratings=10, status="approved",
          created_by=None, categories=(), lat=None, lon=None):
    n = next(_seq)
    db = main.SessionLocal()
    try:
        place = main.Place(latitude=lat if lat is not None else -40.0 - n * 0.01,
                           longitude=lon if lon is not None else 30.0 + n * 0.01,
                           place_name=name, status=status, rating=rating,
                           num_ratings=num_ratings, created_by=created_by)
        for cname in categories:
            cat = db.query(main.Category).filter(
                main.Category.name == cname).first()
            if cat is None:
                cat = main.Category(name=cname, icon_name=cname.lower())
                db.add(cat)
                db.flush()
            place.categories.append(cat)
        db.add(place)
        db.commit()
        return place.id
    finally:
        db.close()


def _fuzzy(q, **params):
    res = client.get("/api/app/places/fuzzy", params={"q": q, **params},
                     headers=params.pop("headers", None) or {})
    assert res.status_code == 200, res.text
    return [r["id"] for r in res.json()["results"]]


# ── spots ────────────────────────────────────────────────────────────────────

def test_a_misspelt_spot_name_finds_the_spot():
    hill = _spot(f"Quillwort Hill {_RUN}")
    assert hill in _fuzzy(f"quilwort hlil {_RUN}")


def test_a_category_word_finds_the_spot_too():
    hall = _spot(f"Zephyrine Hall {_RUN}", categories=("Museum",))
    assert hall in _fuzzy(f"zephyrine musuem {_RUN}")


def test_the_closer_match_ranks_first_whatever_the_rating():
    castle = _spot(f"Brackenridge Castle {_RUN}", rating=3.0)
    cattle = _spot(f"Brackenridge Cattle {_RUN}", rating=5.0)
    ids = _fuzzy(f"brackenridge castle {_RUN}")
    assert ids.index(castle) < ids.index(cattle)


def test_equal_matches_fall_back_to_explores_rating_order():
    abbey = _spot(f"Marrowgate Abbey {_RUN}", rating=4.0, num_ratings=9)
    priory = _spot(f"Marrowgate Priory {_RUN}", rating=4.8, num_ratings=3)
    ids = _fuzzy(f"marrowgate {_RUN}")
    assert ids.index(priory) < ids.index(abbey)


def test_a_guest_sees_approved_spots_only():
    _, _ = _account()
    pending = _spot(f"Tumbledown Pending {_RUN}", status="pending",
                    created_by="someone_else@test.com")
    rejected = _spot(f"Tumbledown Rejected {_RUN}", status="rejected")
    ids = _fuzzy(f"tumbledown {_RUN}")
    assert pending not in ids and rejected not in ids


def test_a_signed_in_traveller_also_finds_their_own_pending_spot():
    email, headers = _account()
    mine = _spot(f"Wickerbrook Mine {_RUN}", status="pending", created_by=email)
    theirs = _spot(f"Wickerbrook Theirs {_RUN}", status="pending",
                   created_by="stranger@test.com")
    res = client.get("/api/app/places/fuzzy",
                     params={"q": f"wickerbrook {_RUN}", "email": email},
                     headers=headers)
    assert res.status_code == 200, res.text
    ids = [r["id"] for r in res.json()["results"]]
    assert mine in ids and theirs not in ids


def test_an_email_must_be_proven_like_every_other_actor():
    email, _ = _account()
    res = client.get("/api/app/places/fuzzy",
                     params={"q": "anything", "email": email})
    assert res.status_code == 401


def test_a_blank_query_returns_no_results_not_an_error():
    for q in ("", "   "):
        res = client.get("/api/app/places/fuzzy", params={"q": q})
        assert res.status_code == 200
        assert res.json()["results"] == []


def test_results_carry_a_score_and_respect_the_limit():
    for i in range(4):
        _spot(f"Limitstone {i} {_RUN}")
    res = client.get("/api/app/places/fuzzy",
                     params={"q": f"limitstone {_RUN}", "limit": 2})
    body = res.json()
    assert len(body["results"]) == 2
    assert all(0 < r["score"] <= 1 for r in body["results"])


# ── areas: Photon when Nominatim finds nothing ───────────────────────────────

_PHOTON_EDINBURGH = {"features": [
    {"geometry": {"type": "Point", "coordinates": [-3.1883749, 55.9533456]},
     "properties": {"name": "Edinburgh Waverley", "osm_type": "N",
                    "osm_id": 7149998196, "type": "house",
                    "state": "Scotland", "country": "United Kingdom"}},
    {"geometry": {"type": "Point", "coordinates": [-3.1883749, 55.9533456]},
     "properties": {"name": "Edinburgh", "osm_type": "R", "osm_id": 1920901,
                    "type": "city", "state": "Scotland",
                    "country": "United Kingdom",
                    "extent": [-3.4495326, 56.0040837, -3.0749528, 55.8187919]}},
]}


def _no_nominatim(monkeypatch):
    monkeypatch.setattr(main, "_nominatim_area_candidates", lambda key: [])


def _record_photon(monkeypatch, body=None):
    """Stub Photon with a recorder. A stub that raises would prove nothing:
    _photon_area_candidates turns any exception into 'no answer'."""
    asked = []

    def fetch(key):
        asked.append(key)
        return body if body is not None else _PHOTON_EDINBURGH

    monkeypatch.setattr(main, "_photon_fetch", fetch)
    return asked


def test_a_typo_nominatim_cannot_place_is_answered_by_photon(monkeypatch):
    _no_nominatim(monkeypatch)
    monkeypatch.setattr(main, "_photon_fetch", lambda key: _PHOTON_EDINBURGH)
    cands = main.geocode_area_candidates(f"edinbrugh {_RUN}")
    assert cands, "Photon's answer was dropped"
    top = cands[0]
    # An area with a real extent ranks above a point (the station).
    assert top["osm_type"] == "relation" and top["osm_id"] == 1920901
    assert top["bbox"] == (55.8187919, 56.0040837, -3.4495326, -3.0749528), \
        "extent [w, n, e, s] must become (south, north, west, east)"
    assert (top["lat"], top["lon"]) == (55.9533456, -3.1883749)
    assert top["name"] == "Edinburgh, Scotland, United Kingdom"
    assert cands[1]["osm_type"] == "node" and cands[1]["bbox"] is None


def test_a_nominatim_answer_never_asks_photon(monkeypatch):
    monkeypatch.setattr(main, "_nominatim_area_candidates", lambda key: [{
        "lat": 55.95, "lon": -3.19, "name": "City of Edinburgh",
        "bbox": (55.8, 56.0, -3.4, -3.0), "osm_type": "relation",
        "osm_id": 1920901}])

    asked = _record_photon(monkeypatch)
    assert main.geocode_area_candidates(f"edinburgh {_RUN}")[0]["name"] == \
        "City of Edinburgh"
    assert asked == [], "Photon is only the fallback"


def test_photon_failing_too_degrades_to_no_areas(monkeypatch):
    _no_nominatim(monkeypatch)

    def _down(key):
        raise OSError("photon unreachable")

    monkeypatch.setattr(main, "_photon_fetch", _down)
    res = client.get("/api/app/areas/search", params={"q": f"edinbrugh x{_RUN}"})
    assert res.status_code == 200
    assert res.json() == {"areas": []}


def test_a_silent_lookup_never_asks_photon(monkeypatch):
    # A profile address becomes the traveller's country for Home's automatic
    # top destinations. Nobody sees that lookup, so a fuzzy guess there would
    # quietly become a fact about them.
    _no_nominatim(monkeypatch)
    asked = _record_photon(monkeypatch)
    monkeypatch.setattr(main, "country_from_latlon", lambda lat, lon: "Scotland")
    assert main.country_from_text(f"12 Nowhere Street {_RUN}") is None
    assert main.geocode_exact_candidates(f"lake distrcit {_RUN}") == []
    assert asked == []


def test_a_cached_photon_guess_is_never_served_to_the_exact_path(monkeypatch):
    _no_nominatim(monkeypatch)
    _record_photon(monkeypatch)
    key = f"edinbrugh cached {_RUN}"
    assert main.geocode_area_candidates(key), "the typed search was answered"
    assert main.geocode_exact_candidates(key) == []


def test_a_photon_body_that_is_not_an_object_degrades_to_no_areas(monkeypatch):
    _no_nominatim(monkeypatch)
    for body in (["unexpected"], "Service Unavailable", None, {"features": "x"}):
        monkeypatch.setattr(main, "_photon_fetch", lambda key, b=body: b)
        res = client.get("/api/app/areas/search",
                         params={"q": f"odd body {id(body)} {_RUN}"})
        assert res.status_code == 200, (body, res.text)
        assert res.json() == {"areas": []}


def test_photon_rows_with_unusable_coordinates_are_skipped(monkeypatch):
    _no_nominatim(monkeypatch)
    monkeypatch.setattr(main, "_photon_fetch", lambda key: {"features": [
        {"geometry": {"coordinates": [200.0, 95.0]},
         "properties": {"name": "Nowhere", "osm_type": "R", "osm_id": 1}},
        {"geometry": {}, "properties": {"name": "No point"}},
    ]})
    assert main.geocode_area_candidates(f"broken {_RUN}") == []


def test_areas_holding_goyo_spots_are_listed_first(monkeypatch):
    # Quick Build takes the first area with no picker; for "lake distrcit"
    # Photon ranks a German district above the English Lake District, where
    # GoYo's spots are.
    _spot(f"Buttermere Test {_RUN}", lat=54.54, lon=-3.27)
    monkeypatch.setattr(main, "geocode_area_candidates", lambda q: [
        {"lat": 47.6, "lon": 9.4, "name": "Lake Constance district, Germany",
         "bbox": (47.5, 47.7, 9.3, 9.5), "osm_type": "relation", "osm_id": 62635},
        {"lat": 54.5, "lon": -3.1, "name": "The English Lake District WHS",
         "bbox": (54.3, 54.8, -3.5, -2.7), "osm_type": "relation",
         "osm_id": 9958674},
    ])
    square = {"type": "Polygon", "coordinates": [[[-3.5, 54.3], [-2.7, 54.3],
                                                  [-2.7, 54.8], [-3.5, 54.8],
                                                  [-3.5, 54.3]]]}
    monkeypatch.setattr(main, "fetch_area_polygon", lambda t, i: square)
    res = client.get("/api/app/areas/search", params={"q": "lake distrcit"})
    names = [a["name"] for a in res.json()["areas"]]
    assert names[0] == "The English Lake District WHS"
    assert names[1] == "Lake Constance district, Germany"


def test_an_area_search_result_carries_the_trailheads_switch(monkeypatch):
    # The app builds the spot sheet from this row: without the key, a spot
    # opened from an area search never showed its Trailhead card.
    on = _spot(f"Ben Search Test {_RUN}", lat=57.10, lon=-4.90)
    off = _spot(f"Glen Search Test {_RUN}", lat=57.11, lon=-4.91)
    db = main.SessionLocal()
    try:
        db.get(main.Place, on).trailheads_enabled = True
        db.commit()
    finally:
        db.close()
    monkeypatch.setattr(main, "geocode_area_candidates", lambda q: [
        {"lat": 57.1, "lon": -4.9, "name": "Test Glen", "bbox": (57.0, 57.2, -5.0, -4.8),
         "osm_type": "relation", "osm_id": 1}])
    monkeypatch.setattr(main, "fetch_area_polygon", lambda t, i: None)
    res = client.get("/api/app/places/search", params={"location": f"test glen {_RUN}"})
    assert res.status_code == 200, res.text
    rows = {r["id"]: r for r in res.json()["results"]}
    assert rows[on]["trailheads_enabled"] is True
    assert rows[off]["trailheads_enabled"] is False
