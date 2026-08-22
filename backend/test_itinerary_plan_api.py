"""POST /api/app/itinerary/plan -- the new (v2) planner pipeline exposed as
a thin HTTP adapter over itinerary.plan.plan_trip() (Task C11).

Same hazard as test_place_hours_api.py and test_connect_limits.py:
test_itinerary_engine.py imports `main` bare (no GOYO_DATABASE_URL), so if
it collects first it can point `main` at the real goyo.db before this file
ever runs. The guard below only protects a solo run of this file; running
the full suite together must set GOYO_DATABASE_URL in the shell before
invoking pytest so the very first import of `main` (whichever test module
gets there first) never falls back to the real database.

Every network boundary the route touches -- OSRM (get_route_info),
Nominatim (fetch_area_polygon), Overpass (osm_venues.find_food_venues) and
Open-Meteo (weather.fetch_weather) -- is monkeypatched in every test here.
No test in this file may touch the real network.
"""
import itertools
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                            "_test_itinerary_plan.db")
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


def teardown_module(module):
    """Best-effort cleanup of the scratch database this module created.

    Only ever touches _SCRATCH_DB (a path this file made up itself) --
    never whatever database another test module ended up actually using.
    """
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── Fixtures/helpers ─────────────────────────────────────────────────────────

_place_seq = itertools.count(1)


@pytest.fixture(autouse=True)
def _reset_places():
    """Every test starts from an empty places table.

    Unlike test_place_hours_api.py (which always looks a place up by its own
    id), these tests query by AREA BBOX -- without this, an earlier test's
    places would still be sitting inside the same Kyoto bbox and silently
    leak into a later test that expects the area to be empty.

    SQLite reissues id 1 for the next insert once a table is fully emptied
    (no AUTOINCREMENT keyword on Place.id), so the place_categories
    association rows must be cleared too -- otherwise a later test's fresh
    place can collide with an orphaned (place_id, category_id) row an
    earlier test left behind at that same id.
    """
    db = main.SessionLocal()
    try:
        db.execute(main.place_categories.delete())
        db.query(main.PlaceHours).delete(synchronize_session=False)
        db.query(main.Place).delete(synchronize_session=False)
        db.commit()
    finally:
        db.close()
    yield


_KYOTO_AREA = {
    "name": "Kyoto, Japan",
    "osm_type": "relation",
    "osm_id": 123456,
    "bbox": (34.9, 35.1, 135.6, 135.9),
}


def _make_place(lat: float, lon: float, category_names=(), **overrides) -> int:
    """A fresh, valid, approved Place row inside the Kyoto bbox, with
    whatever categories are named, returning its id."""
    n = next(_place_seq)
    db = main.SessionLocal()
    try:
        place = main.Place(
            latitude=lat,
            longitude=lon,
            place_name=overrides.pop("place_name", f"Test Spot {n}"),
            status=overrides.pop("status", "approved"),
            rating=overrides.pop("rating", 4.2),
            num_ratings=overrides.pop("num_ratings", 50),
            **overrides,
        )
        if category_names:
            cats = []
            for name in category_names:
                cat = db.query(main.Category).filter(main.Category.name == name).first()
                if cat is None:
                    cat = main.Category(name=name, icon_name="star", default_spending_minutes=60)
                    db.add(cat)
                    db.flush()
                cats.append(cat)
            place.categories = cats
        db.add(place)
        db.commit()
        db.refresh(place)
        return place.id
    finally:
        db.close()


def _plan_payload(**overrides):
    base = {
        "area": _KYOTO_AREA,
        "start_date": "2026-09-01",
        "end_date": "2026-09-02",
    }
    base.update(overrides)
    return base


def _stub_network(monkeypatch):
    """Monkeypatch every network boundary the route touches so no test ever
    reaches OSRM, Nominatim, Overpass or Open-Meteo."""
    def fake_route(lat1, lon1, lat2, lon2, mode="driving"):
        # A fixed, fast stand-in for OSRM -- distance/duration values don't
        # need to be realistic, just present and well-shaped.
        dist_km = main.calculate_haversine_km(lat1, lon1, lat2, lon2)
        return dist_km, max(1, round(dist_km * 2))

    monkeypatch.setattr(main, "get_route_info", fake_route)
    monkeypatch.setattr(main, "fetch_area_polygon", lambda osm_type, osm_id: None)
    monkeypatch.setattr(main.itinerary_osm_venues, "find_food_venues", lambda lat, lon, radius_m, limit: [])
    monkeypatch.setattr(main.itinerary_weather, "fetch_weather", lambda lat, lon, start_date, end_date: {})


def _plan_url():
    return "/api/app/itinerary/plan"


# ── Valid request -> a schema_version 2 Plan ─────────────────────────────────

def test_valid_request_returns_a_schema_version_2_plan(monkeypatch):
    _stub_network(monkeypatch)
    _make_place(35.011, 135.768, category_names=["Temple"], place_name="Kinkaku-ji")
    _make_place(35.005, 135.771, category_names=["Museum"], place_name="Kyoto Museum")
    _make_place(34.995, 135.785, category_names=["Park"], place_name="Maruyama Park")

    resp = client.post(_plan_url(), json=_plan_payload())
    assert resp.status_code == 200, resp.text
    body = resp.json()

    assert body["schema_version"] == 2
    assert len(body["days"]) == 2  # 2026-09-01 .. 2026-09-02 inclusive
    assert "unscheduled" in body
    assert "repairs" in body
    assert "summary" in body
    assert body["summary"]["num_days"] == 2

    # At least one of the three seeded places actually got scheduled as a
    # 'spot' leg on some day -- proves the DB rows really flowed all the way
    # through discover -> enrich -> filter -> score -> schedule.
    spot_legs = [leg for day in body["days"] for leg in day["legs"] if leg["kind"] == "spot"]
    assert len(spot_legs) > 0
    for leg in spot_legs:
        assert "buffers" in leg
        assert "reasons" in leg


# ── No eligible places -> a valid EMPTY plan, HTTP 200 ───────────────────────

def test_no_eligible_places_returns_a_valid_empty_plan_not_an_error(monkeypatch):
    """Today's live production case: the place table is nearly empty. The
    app must show "no spots here", not a broken response."""
    _stub_network(monkeypatch)
    # No places created at all in this area -- the bbox query comes back empty.

    resp = client.post(_plan_url(), json=_plan_payload())
    assert resp.status_code == 200, resp.text
    body = resp.json()

    assert body["schema_version"] == 2
    assert len(body["days"]) == 2
    for day in body["days"]:
        spot_legs = [leg for leg in day["legs"] if leg["kind"] == "spot"]
        assert spot_legs == []
    assert body["unscheduled"] == []  # nothing to explain -- there was nothing to lose
    assert body["summary"]["spots_scheduled"] == 0


def test_a_place_outside_the_bbox_is_not_offered_and_needs_no_reason(monkeypatch):
    """A place far from the requested area's bbox must never even reach the
    pipeline -- it is not "excluded with a reason", it was never a
    candidate for this trip in the first place."""
    _stub_network(monkeypatch)
    _make_place(51.5, -0.1, category_names=["Museum"], place_name="London Museum")  # nowhere near Kyoto

    resp = client.post(_plan_url(), json=_plan_payload())
    assert resp.status_code == 200, resp.text
    body = resp.json()
    spot_legs = [leg for day in body["days"] for leg in day["legs"] if leg["kind"] == "spot"]
    assert spot_legs == []


# ── Malformed payload -> 400 with a useful message ───────────────────────────

def test_missing_area_returns_400_with_a_useful_message(monkeypatch):
    _stub_network(monkeypatch)
    resp = client.post(_plan_url(), json={"start_date": "2026-09-01", "end_date": "2026-09-02"})
    assert resp.status_code == 400
    detail = resp.json()["detail"]
    assert "area" in detail.lower()


def test_bad_bbox_returns_400_with_a_useful_message(monkeypatch):
    _stub_network(monkeypatch)
    bad_area = dict(_KYOTO_AREA)
    bad_area["bbox"] = [34.9, 35.1]  # only 2 elements, not 4
    resp = client.post(_plan_url(), json=_plan_payload(area=bad_area))
    assert resp.status_code == 400
    assert "bbox" in resp.json()["detail"].lower()


def test_end_date_before_start_date_returns_400(monkeypatch):
    _stub_network(monkeypatch)
    resp = client.post(_plan_url(), json=_plan_payload(
        start_date="2026-09-05", end_date="2026-09-01"))
    assert resp.status_code == 400


# ── /api/app/itinerary/build still works, unchanged ──────────────────────────

def test_legacy_build_endpoint_still_responds(monkeypatch):
    """C11 is additive -- the shipped app's existing call must keep working
    exactly as before."""
    _stub_network(monkeypatch)
    place_id = _make_place(35.011, 135.768, category_names=["Temple"], place_name="Kinkaku-ji")

    resp = client.post("/api/app/itinerary/build", json={
        "place_ids": [{"id": place_id, "is_must_see": True}],
        "start_datetime": "2026-09-01T09:00:00",
        "end_datetime": "2026-09-01T18:00:00",
        "touring_window_start": "09:00",
        "touring_window_end": "18:00",
        "stay_location": {"lat": 35.0, "lon": 135.77, "name": "Test Base"},
        "trip_type": "round_trip",
        "pace_preference": "relaxed",
        "travel_mode": "driving",
    })
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert "days" in body
    assert "unscheduled" in body
    assert "summary" in body
    assert len(body["days"]) == 1
