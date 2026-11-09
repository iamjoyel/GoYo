"""Travel modes end to end: what the planner accepts, and the times it uses.

The report: "Selecting public transit silently creates a driving itinerary."
Two faults stacked. The app sent "bus", which the planner did not know, so it
fell back to driving. And had it sent "transit", the routing adapter would
have asked OSRM's car profile and labelled the car's minutes "transit" --
the public OSRM server serves nothing else (asked for walking, cycling or
foot, it returns the car route and the car's minutes).

These tests pin the fix: one vocabulary, a 400 for anything outside it, and
times that are never the car's under another mode's name. No test here
touches the real network; OSRM is a fake urlopen and every other boundary is
stubbed the way test_itinerary_plan_api.py stubs it.
"""
import io
import itertools
import json
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                            "_test_travel_modes.db")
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
from itinerary.travel_time import TRANSIT_NOTICE  # noqa: E402

client = TestClient(main.app)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


_place_seq = itertools.count(1)

_KYOTO_AREA = {
    "name": "Kyoto, Japan",
    "osm_type": "relation",
    "osm_id": 123456,
    "bbox": (34.9, 35.1, 135.6, 135.9),
}


@pytest.fixture(autouse=True)
def _clean_state():
    """Empty places, and a fresh plan allowance, for every test."""
    db = main.SessionLocal()
    try:
        db.execute(main.place_categories.delete())
        db.query(main.PlaceHours).delete(synchronize_session=False)
        db.query(main.Place).delete(synchronize_session=False)
        db.commit()
    finally:
        db.close()
    for name in ("plan", "plan_all"):
        main._RATE_STORES.pop(name, None)
    main._ROUTE_CACHE.clear()
    yield


def _make_place(lat, lon):
    n = next(_place_seq)
    db = main.SessionLocal()
    try:
        place = main.Place(latitude=lat, longitude=lon, place_name=f"Spot {n}",
                           status="approved", rating=4.5, num_ratings=80)
        db.add(place)
        db.commit()
        return place.id
    finally:
        db.close()


def _stub_planning_network(monkeypatch, seen_modes):
    def fake_route(lat1, lon1, lat2, lon2, mode="driving"):
        seen_modes.append(mode)
        dist_km = main.calculate_haversine_km(lat1, lon1, lat2, lon2)
        return dist_km, max(1, round(dist_km * 2))

    monkeypatch.setattr(main, "get_route_info", fake_route)
    monkeypatch.setattr(main, "fetch_area_polygon", lambda osm_type, osm_id: None)
    monkeypatch.setattr(main.itinerary_osm_venues, "find_food_venues",
                        lambda lat, lon, radius_m, limit: [])
    monkeypatch.setattr(main.itinerary_weather, "fetch_weather",
                        lambda lat, lon, start_date, end_date: {})


def _plan(travel_mode, monkeypatch):
    seen = []
    _stub_planning_network(monkeypatch, seen)
    first = _make_place(35.011, 135.768)
    second = _make_place(35.003, 135.778)
    response = client.post("/api/app/itinerary/plan", json={
        "area": _KYOTO_AREA,
        "start_date": "2026-09-01",
        "end_date": "2026-09-01",
        "travel_mode": travel_mode,
        "must_see_ids": [first, second],
        "include_meals": False,
    })
    return response, seen


# ── The route: vocabulary, refusal, and saying what was planned ──────────────

def test_bus_from_an_old_build_plans_by_transit_and_says_so(monkeypatch):
    response, seen = _plan("bus", monkeypatch)
    assert response.status_code == 200, response.text
    summary = response.json()["summary"]
    assert summary["travel_mode"] == "transit"
    assert summary["travel_notice"] == TRANSIT_NOTICE
    assert seen and set(seen) == {"transit"}


def test_transit_plans_by_transit_and_says_it_is_an_estimate(monkeypatch):
    response, seen = _plan("transit", monkeypatch)
    assert response.status_code == 200, response.text
    assert response.json()["summary"]["travel_notice"] == TRANSIT_NOTICE
    assert set(seen) == {"transit"}


def test_driving_names_its_mode_and_carries_no_estimate_notice(monkeypatch):
    response, seen = _plan("driving", monkeypatch)
    assert response.status_code == 200, response.text
    summary = response.json()["summary"]
    assert summary["travel_mode"] == "driving"
    assert "travel_notice" not in summary


def test_an_unknown_mode_is_a_400_not_a_driving_plan(monkeypatch):
    response, seen = _plan("hovercraft", monkeypatch)
    assert response.status_code == 400
    assert "travel_mode" in response.json()["detail"]
    assert seen == []   # nothing was routed, by car or otherwise


# ── The routing adapter: OSRM's car is never another mode's time ─────────────

class _FakeOsrm:
    """urlopen stand-in: a 2.0 km route the car does in 5 minutes."""

    def __init__(self):
        self.urls = []

    def __call__(self, req, timeout=None):
        self.urls.append(req.full_url)
        body = json.dumps({"code": "Ok",
                           "routes": [{"distance": 2000.0, "duration": 300.0}]})
        return io.BytesIO(body.encode("utf-8"))


def test_the_router_is_only_ever_asked_for_the_car_profile(monkeypatch):
    fake = _FakeOsrm()
    monkeypatch.setattr(main.urllib.request, "urlopen", fake)
    for mode in ("driving", "transit", "walking", "cycling"):
        main._fetch_route_info(35.0, 135.7, 35.01, 135.71, mode)
    assert len(fake.urls) == 4
    assert all("/route/v1/driving/" in url for url in fake.urls)


@pytest.mark.parametrize("mode,minutes", [
    ("driving", 5),     # the router's own time
    ("walking", 27),    # 2.0 km at 4.5 km/h
    ("cycling", 8),     # 2.0 km at 15 km/h
    ("transit", 17),    # 10 min to a stop and wait, then 2.0 km at 18 km/h
])
def test_each_mode_gets_its_own_time_over_the_routed_distance(monkeypatch, mode, minutes):
    monkeypatch.setattr(main.urllib.request, "urlopen", _FakeOsrm())
    assert main._fetch_route_info(35.0, 135.7, 35.01, 135.71, mode) == (2.0, minutes)


def test_with_the_router_down_transit_still_is_not_the_cars_estimate(monkeypatch):
    def down(req, timeout=None):
        raise OSError("no route to host")

    monkeypatch.setattr(main.urllib.request, "urlopen", down)
    km_driving, driving = main._fetch_route_info(35.0, 135.7, 35.05, 135.75, "driving")
    km_transit, transit = main._fetch_route_info(35.0, 135.7, 35.05, 135.75, "transit")
    assert km_driving == km_transit
    assert transit > driving


def test_if_routing_itself_breaks_a_walk_is_still_timed_as_a_walk(monkeypatch):
    # _plan_travel_fn's last line of defence used to time every mode at
    # 30 km/h, so a broken router quietly made a walking trip a car trip.
    def broken(*args, **kwargs):
        raise RuntimeError("router adapter bug")

    monkeypatch.setattr(main, "get_route_info", broken)
    km, minutes = main._plan_travel_fn(35.0, 135.7, 35.01, 135.71, "walking")
    assert minutes == round(km / 4.5 * 60)
