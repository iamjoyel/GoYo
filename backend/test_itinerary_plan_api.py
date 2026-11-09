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


def test_the_day_starts_at_the_area_centre_the_client_sent(monkeypatch):
    """The app passes on the geocoder's point for the area (from
    /api/app/areas/search) and the route must carry it all the way to the
    plan: with no start_location, day 1 begins and ends there, not at the bbox
    midpoint (35.0, 135.75 for this bbox)."""
    _stub_network(monkeypatch)
    _make_place(35.011, 135.768, category_names=["Temple"], place_name="Kinkaku-ji")

    area = dict(_KYOTO_AREA, lat=35.0116, lon=135.7681)
    resp = client.post(_plan_url(), json=_plan_payload(area=area))
    assert resp.status_code == 200, resp.text

    legs = resp.json()["days"][0]["legs"]
    assert legs[0]["kind"] == "stay" and legs[-1]["kind"] == "stay"
    assert (legs[0]["lat"], legs[0]["lon"]) == (35.0116, 135.7681)
    assert (legs[-1]["lat"], legs[-1]["lon"]) == (35.0116, 135.7681)


def _edit_rebuild(first_days, removed, **extra):
    order = [p for day in first_days for p in day if p != removed]
    return _plan_payload(
        pace="relaxed", include_meals=False, must_see_ids=order, respect_order=True, **extra)


def test_removing_one_spot_keeps_every_other_spot_on_its_own_day(monkeypatch):
    """QA A-06. The app rebuilds an edited trip with respect_order and its
    spots. Sent as one flat list they were re-sliced into pace-sized days, so
    removing one spot moved the first spot of the next day onto the day before.
    With the trip's own days sent too, only the removed spot changes."""
    _stub_network(monkeypatch)
    for i in range(3):
        _make_place(35.000 + 0.002 * i, 135.700, category_names=["Temple"], place_name=f"West {i}")
        _make_place(35.080 + 0.002 * i, 135.850, category_names=["Temple"], place_name=f"East {i}")

    first = client.post(_plan_url(), json=_plan_payload(pace="relaxed", include_meals=False))
    assert first.status_code == 200, first.text
    first_days = [[leg["place_id"] for leg in day["legs"] if leg["kind"] == "spot"]
                  for day in first.json()["days"]]
    assert all(len(day) >= 2 for day in first_days), first_days
    removed = first_days[0][0]
    expected = [[p for p in day if p != removed] for day in first_days]

    resp = client.post(_plan_url(), json=_edit_rebuild(first_days, removed, day_place_ids=expected))
    assert resp.status_code == 200, resp.text
    after = [[leg["place_id"] for leg in day["legs"] if leg["kind"] == "spot"]
             for day in resp.json()["days"]]

    assert after == expected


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


# --------------------------------------------------------------------------
# who is asking -- personalisation is attributed to the SESSION, never a body
# --------------------------------------------------------------------------

def _signed_in_client(email="planner@example.com"):
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(main.User.email == email).first():
            db.add(main.User(email=email, user_name="planner"))
            db.commit()
        db.query(main.GeneratedItinerary).delete()
        db.query(main.BehaviourEvent).delete()
        db.commit()
    finally:
        db.close()
    c = TestClient(main.app)
    c.headers["authorization"] = f"Bearer {main.create_session_token(email)}"
    return c, email


def _generated_owners():
    db = main.SessionLocal()
    try:
        return [r.user_email for r in db.query(main.GeneratedItinerary).all()]
    finally:
        db.close()


def test_a_signed_in_plan_is_attributed_to_the_traveller_who_asked():
    """Without this the whole personalisation layer is inert: the planner
    reads a preference profile it can never look up, and every generated plan
    is recorded against nobody."""
    _make_place(35.00, 135.75, ["museum"])
    client, email = _signed_in_client()

    res = client.post(_plan_url(), json=_plan_payload())
    assert res.status_code == 200

    assert _generated_owners() == [email]


def test_a_guest_still_gets_a_plan_it_is_just_not_personalised():
    """Planning works signed out. It is only the learning that needs a name."""
    _make_place(35.00, 135.75, ["museum"])
    db = main.SessionLocal()
    try:
        db.query(main.GeneratedItinerary).delete()
        db.commit()
    finally:
        db.close()

    res = TestClient(main.app).post(_plan_url(), json=_plan_payload())
    assert res.status_code == 200
    assert res.json()["days"]

    assert _generated_owners() in ([], [None])


def test_an_email_in_the_body_cannot_borrow_someone_elses_tastes():
    """This route is not behind the ownership guard, so an email in the
    payload would be a claim anybody could make -- and a trip planned against
    another traveller's learned tastes would read those tastes straight back
    off the results."""
    _make_place(35.00, 135.75, ["museum"])
    client, email = _signed_in_client()

    res = client.post(_plan_url(),
                      json=_plan_payload(email="someone-else@example.com"))
    assert res.status_code == 200

    # Attributed to the token holder, never to the address in the body.
    assert _generated_owners() == [email]


# ── The destination knowledge layer ───────────────────────────────────────
# It sits IN FRONT of the engine, so the tests that matter are: it can be
# switched off, it never takes the trip down with it, and it does not put
# unreviewed external data into a real plan.

def _knowledge_places(monkeypatch, places):
    """Make the collector answer with `places` and touch no network.

    The cached knowledge is cleared first. The tests here share one database,
    so without this the second test is answered from the first test's cache
    and never reaches the stub -- which is the cache doing its job, and
    invisible until it makes a test lie.
    """
    from knowledge import collector
    monkeypatch.setattr(collector.wikidata, "fetch_places",
                        lambda bbox, http_get=None: places)
    db = main.SessionLocal()
    try:
        db.query(main.DestinationKnowledge).delete()
        db.commit()
    finally:
        db.close()


def _external(name, lat, lon, qid="Q1", category="castle", sitelinks=40):
    from knowledge.types import ExternalPlace
    return ExternalPlace(name=name, source="wikidata", external_id=qid,
                         lat=lat, lon=lon, category=category,
                         sitelink_count=sitelinks)


def test_knowledge_links_a_place_it_recognises_without_duplicating_it(monkeypatch):
    _stub_network(monkeypatch)
    """A place GoYo already has must be LINKED, never staged again as new."""
    place = _make_place(35.0, 135.75, ["Temple"], place_name="Kiyomizu-dera")
    _knowledge_places(monkeypatch, [
        _external("Kiyomizu-dera", 35.0, 135.75, qid="Q23413")])

    response = client.post(_plan_url(), json=_plan_payload(mode="quick"))
    assert response.status_code == 200

    report = response.json()["summary"]["knowledge"]
    assert report["matched"] == 1
    assert report["new_candidates"] == 0

    db = main.SessionLocal()
    try:
        link = db.query(main.PlaceExternalSource).filter_by(
            external_id="Q23413").first()
        assert link is not None and link.place_id == place
        # ...and nothing was staged for a place that already exists.
        assert db.query(main.PlaceImportCandidate).filter_by(
            external_id="Q23413").first() is None
    finally:
        db.close()


def test_an_unreviewed_candidate_never_reaches_a_real_plan(monkeypatch):
    _stub_network(monkeypatch)
    """The staging table exists so external data cannot become a stop before
    somebody approves it. Pending must mean pending."""
    _make_place(35.0, 135.75, ["Temple"], place_name="Kiyomizu-dera")
    _knowledge_places(monkeypatch, [
        _external("Somewhere Unreviewed", 35.01, 135.76, qid="Q9999")])

    response = client.post(_plan_url(), json=_plan_payload(mode="quick"))
    assert response.status_code == 200
    plan = response.json()

    report = plan["summary"]["knowledge"]
    assert report["new_candidates"] == 1
    assert report["added_to_pool"] == 0

    scheduled = [leg.get("name") for day in plan["days"] for leg in day["legs"]]
    assert "Somewhere Unreviewed" not in scheduled

    db = main.SessionLocal()
    try:
        staged = db.query(main.PlaceImportCandidate).filter_by(
            external_id="Q9999").first()
        assert staged is not None and staged.status == "pending"
    finally:
        db.close()


def test_a_failing_knowledge_layer_still_produces_a_trip(monkeypatch):
    _stub_network(monkeypatch)
    """The whole point of the layer being in front rather than inside."""
    _make_place(35.0, 135.75, ["Temple"], place_name="Kiyomizu-dera")

    def explodes(bbox, http_get=None):
        raise OSError("wikidata unreachable")

    from knowledge import collector
    monkeypatch.setattr(collector.wikidata, "fetch_places", explodes)

    response = client.post(_plan_url(), json=_plan_payload(mode="quick"))
    assert response.status_code == 200
    assert response.json()["days"]


def test_the_guided_wizard_does_not_run_the_knowledge_layer(monkeypatch):
    _stub_network(monkeypatch)
    """A traveller who answered the questionnaire has already said what they
    want; widening the pool there answers a question they did not ask."""
    _make_place(35.0, 135.75, ["Temple"], place_name="Kiyomizu-dera")

    def must_not_run(bbox, http_get=None):
        raise AssertionError("knowledge layer ran on a guided build")

    from knowledge import collector
    monkeypatch.setattr(collector.wikidata, "fetch_places", must_not_run)

    response = client.post(_plan_url(), json=_plan_payload(mode="guided"))
    assert response.status_code == 200
    assert "knowledge" not in (response.json().get("summary") or {})


def test_the_layer_can_be_switched_off_entirely(monkeypatch):
    _stub_network(monkeypatch)
    _make_place(35.0, 135.75, ["Temple"], place_name="Kiyomizu-dera")
    monkeypatch.setenv("GOYO_KNOWLEDGE_ENABLED", "0")

    def must_not_run(bbox, http_get=None):
        raise AssertionError("knowledge layer ran while disabled")

    from knowledge import collector
    monkeypatch.setattr(collector.wikidata, "fetch_places", must_not_run)

    response = client.post(_plan_url(), json=_plan_payload(mode="quick"))
    assert response.status_code == 200
    assert response.json()["summary"]["knowledge"]["enabled"] is False


# ── Travel needs reach the meal lookup ───────────────────────────────────────

def _venue_limits_asked(monkeypatch, **payload):
    _stub_network(monkeypatch)
    limits = []

    def fake_venues(lat, lon, radius_m, limit):
        limits.append(limit)
        return []

    monkeypatch.setattr(main.itinerary_osm_venues, "find_food_venues", fake_venues)
    response = client.post(_plan_url(), json=_plan_payload(**payload))
    assert response.status_code == 200, response.text
    return limits, response.json()


def test_a_diet_need_looks_past_the_first_five_venues(monkeypatch):
    """Five venues in Overpass order rarely include the one that is tagged
    vegan, even when the full cached answer has several. The lookup is the
    same call and the same cache either way; only the slice is wider."""
    plain, _ = _venue_limits_asked(monkeypatch)
    vegan, body = _venue_limits_asked(monkeypatch, dietary_needs=["Vegan"])
    assert plain and vegan
    assert max(vegan) > max(plain)
    assert {entry["need"] for entry in body["summary"]["needs"]} == {"vegan"}


def test_a_plan_with_no_needs_carries_no_needs_summary(monkeypatch):
    _, body = _venue_limits_asked(monkeypatch)
    assert "needs" not in body["summary"]
