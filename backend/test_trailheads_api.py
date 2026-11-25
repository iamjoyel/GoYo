"""Trailheads on a spot: the place switch, the admin CRUD, the app's read
route, and the two things a trailhead must never change.

A hill spot's coordinate is its summit. Trailheads say where the walk starts,
but the spot's own latitude/longitude and its check-in stay exactly as they
were: no trailhead route writes `places.latitude`/`longitude`, and a claim made
at a trailhead is refused as too far from the spot. Both are pinned here.

The routes (paths, previews, the OSM import) are in
test_trailhead_routes_api.py.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import itertools
import json
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_trailheads_api.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from sqlalchemy import inspect, text  # noqa: E402

client = TestClient(main.app)

ADMIN = "trailheads_admin@test.com"
OWNER = "th_owner@example.com"
OTHER = "th_other@example.com"
_seq = itertools.count(1)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _wipe():
    db = main.SessionLocal()
    for model in (main.HikingRoute, main.Trailhead, main.PlaceVisit, main.Place):
        db.query(model).delete()
    db.query(main.User).filter(main.User.email.in_([OWNER, OTHER])).delete(
        synchronize_session=False)
    db.commit()
    db.close()
    # The accounts are re-created with new ids: a cached id would be the
    # deleted row's (routes take the account from the token's cached id).
    main._TOKEN_VERSIONS.clear()
    main.AccessGuardMiddleware._auth_hits.clear()
    main._invalidate_places_cache()


@pytest.fixture(autouse=True)
def _clean(monkeypatch):
    _wipe()
    # Nothing in this file may reach Open-Meteo or Overpass.
    monkeypatch.setattr(main, "_trails_http_get",
                        lambda url, **kw: None, raising=False)
    yield
    _wipe()   # CI runs every file against one database: leave no rows behind


def _ensure_user(email, role="User"):
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(main.User.email == email).first():
            db.add(main.User(user_name=email.split("@")[0], email=email,
                             password="x", role=role, status="Active",
                             joined="2026-01-01"))
            db.commit()
    finally:
        db.close()


def _admin_headers():
    _ensure_user(ADMIN, role="Admin")
    return {"Authorization": f"Bearer {main.create_session_token(ADMIN, amr='otp')}"}


def _user_headers(email):
    _ensure_user(email)
    return {"Authorization": f"Bearer {main.create_session_token(email)}"}


def _make_place(**fields) -> int:
    """A spot with a unique coordinate (the table is unique on the pair)."""
    n = next(_seq)
    db = main.SessionLocal()
    try:
        place = main.Place(
            latitude=fields.pop("latitude", 47.0 + n * 0.05),
            longitude=fields.pop("longitude", 8.0 + n * 0.05),
            place_name=fields.pop("place_name", f"Hill {n}"),
            status=fields.pop("status", "approved"),
            **fields)
        db.add(place)
        db.commit()
        return place.id
    finally:
        db.close()


def _place_row(place_id):
    db = main.SessionLocal()
    try:
        return db.query(main.Place).filter(main.Place.id == place_id).first()
    finally:
        db.close()


def _place_payload(place_id, **extra):
    p = _place_row(place_id)
    body = {"place_name": p.place_name, "latitude": p.latitude,
            "longitude": p.longitude, "is_paid": False, "is_24_hours": False,
            "category_ids": []}
    body.update(extra)
    return body


def _raw(method, url, body, headers):
    # json.dumps writes the NaN / Infinity literals a hostile client sends.
    return client.request(method, url,
                          headers={**headers, "Content-Type": "application/json"},
                          content=json.dumps(body, allow_nan=True))


# ── B1: the switch on the place, and the two new tables ─────────────────────

def test_both_tables_exist_after_startup():
    tables = set(inspect(main.engine).get_table_names())
    assert {"trailheads", "hiking_routes"} <= tables


def test_the_switch_is_an_additive_column():
    """places already shipped: create_all would never add the column to it,
    so without this entry Postgres 500s on the first places query."""
    assert ("places", "trailheads_enabled", "BOOLEAN", "BOOLEAN") in main._ADDITIVE_COLUMNS


def test_an_admin_put_without_the_field_leaves_it_as_it_was():
    """An older dashboard that never sends the field must change nothing."""
    pid = _make_place(trailheads_enabled=True)
    res = client.put(f"/api/admin/places/{pid}", json=_place_payload(pid),
                     headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert res.json()["trailheads_enabled"] is True
    assert _place_row(pid).trailheads_enabled is True


def test_an_admin_put_with_false_switches_it_off():
    pid = _make_place(trailheads_enabled=True)
    res = client.put(f"/api/admin/places/{pid}",
                     json=_place_payload(pid, trailheads_enabled=False),
                     headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert _place_row(pid).trailheads_enabled is False


def test_an_explicit_null_on_update_does_not_write_null():
    pid = _make_place(trailheads_enabled=True)
    res = client.put(f"/api/admin/places/{pid}",
                     json=_place_payload(pid, trailheads_enabled=None),
                     headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert _place_row(pid).trailheads_enabled is True


@pytest.mark.parametrize("sent", [{}, {"trailheads_enabled": None}])
def test_creating_a_place_without_a_value_stores_false(sent):
    n = next(_seq)
    body = {"place_name": f"New {n}", "latitude": 46.0 + n * 0.05,
            "longitude": 7.0 + n * 0.05, "is_paid": False,
            "is_24_hours": False, "category_ids": [], **sent}
    res = client.post("/api/admin/places", json=body, headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert res.json()["trailheads_enabled"] is False
    assert _place_row(res.json()["id"]).trailheads_enabled is False


def test_creating_a_place_with_the_box_ticked_stores_true():
    n = next(_seq)
    body = {"place_name": f"New {n}", "latitude": 46.0 + n * 0.05,
            "longitude": 7.0 + n * 0.05, "is_paid": False,
            "is_24_hours": False, "category_ids": [], "trailheads_enabled": True}
    res = client.post("/api/admin/places", json=body, headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert _place_row(res.json()["id"]).trailheads_enabled is True


def test_a_traveller_submission_cannot_switch_trailheads_on():
    """save_app_place builds the row from what a traveller really supplies."""
    n = next(_seq)
    body = {"place_name": f"Mine {n}", "latitude": 45.0 + n * 0.05,
            "longitude": 6.0 + n * 0.05, "created_by": OWNER,
            "trailheads_enabled": True}
    res = client.post("/api/app/places", json=body, headers=_user_headers(OWNER))
    assert res.status_code == 200, res.text
    assert _place_row(res.json()["id"]).trailheads_enabled is False


def test_the_app_places_list_carries_the_switch():
    on = _make_place(trailheads_enabled=True)
    off = _make_place()
    legacy = _make_place()
    # A row from before the column existed holds NULL; it reads as off.
    with main.engine.connect() as conn:
        conn.execute(text("UPDATE places SET trailheads_enabled = NULL WHERE id = :i"),
                     {"i": legacy})
        conn.commit()
    main._invalidate_places_cache()
    by_id = {p["id"]: p for p in client.get("/api/app/places").json()}
    assert by_id[on]["trailheads_enabled"] is True
    assert by_id[off]["trailheads_enabled"] is False
    assert by_id[legacy]["trailheads_enabled"] is False


def test_switching_it_on_reaches_the_cached_places_list():
    pid = _make_place()
    assert {p["id"]: p for p in client.get("/api/app/places").json()}[pid][
        "trailheads_enabled"] is False
    client.put(f"/api/admin/places/{pid}",
               json=_place_payload(pid, trailheads_enabled=True),
               headers=_admin_headers())
    assert {p["id"]: p for p in client.get("/api/app/places").json()}[pid][
        "trailheads_enabled"] is True


def test_the_audit_trail_names_the_switch():
    pid = _make_place()
    client.put(f"/api/admin/places/{pid}",
               json=_place_payload(pid, trailheads_enabled=True),
               headers=_admin_headers())
    db = main.SessionLocal()
    try:
        row = (db.query(main.AuditLog).filter(main.AuditLog.action == "place_update")
               .order_by(main.AuditLog.id.desc()).first())
    finally:
        db.close()
    assert "trailheads no -> yes" in row.detail


# ── B2/B3: admin trailhead CRUD ─────────────────────────────────────────────

def _coords(place_id):
    """The place's coordinates exactly as stored, to compare byte for byte."""
    with main.engine.connect() as conn:
        return tuple(conn.execute(
            text("SELECT latitude, longitude FROM places WHERE id = :i"),
            {"i": place_id}).one())


def _th_body(**extra):
    body = {"name": "North car park", "description": "Pay and display",
            "latitude": 47.001, "longitude": 8.002, "is_recommended": False}
    body.update(extra)
    return body


def _create_th(place_id, **extra):
    res = client.post(f"/api/admin/places/{place_id}/trailheads",
                      json=_th_body(**extra), headers=_admin_headers())
    assert res.status_code == 200, res.text
    return res.json()


def _list_th(place_id):
    res = client.get(f"/api/admin/places/{place_id}/trailheads",
                     headers=_admin_headers())
    assert res.status_code == 200, res.text
    return res.json()


def _add_route_row(trailhead_id, **fields):
    """A stored route without going through the route API (that file tests it)."""
    db = main.SessionLocal()
    try:
        row = main.HikingRoute(
            trailhead_id=trailhead_id, name=fields.pop("name", "Path"),
            source="drawn", terrain="normal",
            path=json.dumps(fields.pop("path", [[47.0, 8.0, 500.0], [47.01, 8.01, 560.0]])),
            distance_m=fields.pop("distance_m", 1200),
            elevation_gain_m=fields.pop("elevation_gain_m", 60),
            duration_min=fields.pop("duration_min", 22),
            is_primary=fields.pop("is_primary", False),
            sort_order=fields.pop("sort_order", 0), **fields)
        db.add(row)
        db.commit()
        return row.id
    finally:
        db.close()


def test_create_list_edit_and_delete_a_trailhead():
    pid = _make_place(trailheads_enabled=True)
    th = _create_th(pid)
    assert th["place_id"] == pid
    assert th["name"] == "North car park"
    assert th["description"] == "Pay and display"
    assert (th["latitude"], th["longitude"]) == (47.001, 8.002)
    assert th["routes"] == []
    assert set(th) == {"id", "place_id", "name", "description", "latitude",
                       "longitude", "is_recommended", "sort_order", "routes"}

    assert [t["id"] for t in _list_th(pid)] == [th["id"]]

    res = client.put(f"/api/admin/trailheads/{th['id']}",
                     json={"name": "  South gate  "}, headers=_admin_headers())
    assert res.status_code == 200, res.text
    edited = res.json()
    assert edited["name"] == "South gate"
    # Partial: what was not sent is kept.
    assert edited["description"] == "Pay and display"
    assert (edited["latitude"], edited["longitude"]) == (47.001, 8.002)

    res = client.delete(f"/api/admin/trailheads/{th['id']}", headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert _list_th(pid) == []


def test_the_admin_list_carries_routes_with_their_elevations():
    pid = _make_place(trailheads_enabled=True)
    th = _create_th(pid)
    rid = _add_route_row(th["id"], is_primary=True)
    route = _list_th(pid)[0]["routes"][0]
    assert route == {"id": rid, "trailhead_id": th["id"], "name": "Path",
                     "source": "drawn", "terrain": "normal", "is_primary": True,
                     "sort_order": 0,
                     "path": [[47.0, 8.0, 500.0], [47.01, 8.01, 560.0]],
                     "distance_m": 1200, "elevation_gain_m": 60, "duration_min": 22}


def test_the_first_trailhead_on_a_spot_is_recommended():
    pid = _make_place(trailheads_enabled=True)
    first = _create_th(pid, is_recommended=False)
    second = _create_th(pid, name="East stile", latitude=47.003)
    assert first["is_recommended"] is True
    assert second["is_recommended"] is False
    assert second["sort_order"] > first["sort_order"]


def test_recommending_a_trailhead_is_exclusive():
    pid = _make_place(trailheads_enabled=True)
    a = _create_th(pid)
    b = _create_th(pid, name="B", latitude=47.003)
    c = _create_th(pid, name="C", latitude=47.004, is_recommended=True)
    flags = {t["id"]: t["is_recommended"] for t in _list_th(pid)}
    assert flags == {a["id"]: False, b["id"]: False, c["id"]: True}

    res = client.put(f"/api/admin/trailheads/{b['id']}",
                     json={"is_recommended": True}, headers=_admin_headers())
    assert res.status_code == 200, res.text
    flags = {t["id"]: t["is_recommended"] for t in _list_th(pid)}
    assert flags == {a["id"]: False, b["id"]: True, c["id"]: False}


def test_recommending_on_one_spot_leaves_another_spots_trailheads_alone():
    one = _make_place(trailheads_enabled=True)
    two = _make_place(trailheads_enabled=True)
    other = _create_th(two)
    _create_th(one, is_recommended=True)
    assert _list_th(two)[0]["id"] == other["id"]
    assert _list_th(two)[0]["is_recommended"] is True


def test_deleting_the_recommended_trailhead_promotes_the_next():
    pid = _make_place(trailheads_enabled=True)
    a = _create_th(pid)
    b = _create_th(pid, name="B", latitude=47.003)
    c = _create_th(pid, name="C", latitude=47.004)
    assert client.delete(f"/api/admin/trailheads/{a['id']}",
                         headers=_admin_headers()).status_code == 200
    flags = {t["id"]: t["is_recommended"] for t in _list_th(pid)}
    assert flags == {b["id"]: True, c["id"]: False}


def test_deleting_a_trailhead_deletes_its_routes():
    pid = _make_place(trailheads_enabled=True)
    th = _create_th(pid)
    _add_route_row(th["id"])
    client.delete(f"/api/admin/trailheads/{th['id']}", headers=_admin_headers())
    db = main.SessionLocal()
    try:
        assert db.query(main.HikingRoute).count() == 0
    finally:
        db.close()


def test_deleting_a_spot_deletes_its_trailheads_and_routes():
    """SQLite does not enforce the cascade, so the place delete does it."""
    pid = _make_place(trailheads_enabled=True)
    th = _create_th(pid)
    _add_route_row(th["id"])
    res = client.delete(f"/api/admin/places/{pid}", headers=_admin_headers())
    assert res.status_code == 200, res.text
    db = main.SessionLocal()
    try:
        assert db.query(main.Trailhead).count() == 0
        assert db.query(main.HikingRoute).count() == 0
    finally:
        db.close()


def test_every_trailhead_operation_leaves_the_spots_coordinates_byte_identical():
    pid = _make_place(trailheads_enabled=True, latitude=55.9441234,
                      longitude=-3.1618765)
    before = _coords(pid)
    th = _create_th(pid, latitude=55.95, longitude=-3.17)
    assert _coords(pid) == before
    _list_th(pid)
    assert _coords(pid) == before
    client.put(f"/api/admin/trailheads/{th['id']}",
               json={"latitude": 55.951, "longitude": -3.171, "is_recommended": True},
               headers=_admin_headers())
    assert _coords(pid) == before
    client.delete(f"/api/admin/trailheads/{th['id']}", headers=_admin_headers())
    assert _coords(pid) == before


def test_a_missing_place_or_trailhead_is_a_404():
    h = _admin_headers()
    assert client.get("/api/admin/places/999999/trailheads", headers=h).status_code == 404
    assert client.post("/api/admin/places/999999/trailheads", json=_th_body(),
                       headers=h).status_code == 404
    assert client.put("/api/admin/trailheads/999999", json={"name": "x"},
                      headers=h).status_code == 404
    assert client.delete("/api/admin/trailheads/999999", headers=h).status_code == 404


def test_a_non_admin_is_refused():
    pid = _make_place(trailheads_enabled=True)
    for headers in ({}, _user_headers(OWNER)):
        assert client.get(f"/api/admin/places/{pid}/trailheads",
                          headers=headers).status_code in (401, 403)
        assert client.post(f"/api/admin/places/{pid}/trailheads", json=_th_body(),
                           headers=headers).status_code in (401, 403)
    db = main.SessionLocal()
    try:
        assert db.query(main.Trailhead).count() == 0
    finally:
        db.close()


def test_each_change_is_audited():
    pid = _make_place(trailheads_enabled=True)
    th = _create_th(pid)
    client.put(f"/api/admin/trailheads/{th['id']}", json={"name": "Renamed"},
               headers=_admin_headers())
    client.delete(f"/api/admin/trailheads/{th['id']}", headers=_admin_headers())
    db = main.SessionLocal()
    try:
        actions = [a for (a,) in db.query(main.AuditLog.action).filter(
            main.AuditLog.action.like("trailhead_%")).all()]
    finally:
        db.close()
    for action in ("trailhead_create", "trailhead_update", "trailhead_delete"):
        assert action in actions


@pytest.mark.parametrize("field", ["latitude", "longitude"])
@pytest.mark.parametrize("bad", [float("nan"), float("inf"), "NaN", 1e9])
def test_a_coordinate_that_is_not_on_earth_is_a_422_naming_the_field(field, bad):
    pid = _make_place(trailheads_enabled=True)
    res = _raw("POST", f"/api/admin/places/{pid}/trailheads",
               _th_body(**{field: bad}), _admin_headers())
    assert res.status_code == 422, res.text
    assert ["body", field] in [e["loc"] for e in res.json()["detail"]]


def test_a_nan_coordinate_on_update_is_a_422():
    pid = _make_place(trailheads_enabled=True)
    th = _create_th(pid)
    res = _raw("PUT", f"/api/admin/trailheads/{th['id']}",
               {"latitude": float("nan")}, _admin_headers())
    assert res.status_code == 422, res.text


@pytest.mark.parametrize("name", ["", "   ", "x" * 121])
def test_a_name_that_is_empty_or_too_long_is_a_422(name):
    pid = _make_place(trailheads_enabled=True)
    res = client.post(f"/api/admin/places/{pid}/trailheads",
                      json=_th_body(name=name), headers=_admin_headers())
    assert res.status_code == 422, res.text


def test_a_description_over_600_characters_is_a_422():
    pid = _make_place(trailheads_enabled=True)
    res = client.post(f"/api/admin/places/{pid}/trailheads",
                      json=_th_body(description="x" * 601), headers=_admin_headers())
    assert res.status_code == 422, res.text


def test_an_explicit_null_on_update_never_blanks_a_required_field():
    pid = _make_place(trailheads_enabled=True)
    th = _create_th(pid)
    res = client.put(f"/api/admin/trailheads/{th['id']}",
                     json={"name": None, "latitude": None, "description": None},
                     headers=_admin_headers())
    assert res.status_code == 200, res.text
    out = res.json()
    assert out["name"] == "North car park"
    assert out["latitude"] == 47.001
    # description is optional, so clearing it is a real edit.
    assert out["description"] is None


# ── B5: the app's read route ────────────────────────────────────────────────

def _app_trailheads(place_id, email=None):
    return client.get(f"/api/app/places/{place_id}/trailheads",
                      headers=_user_headers(email) if email else {})


def test_a_spot_with_trailheads_switched_off_serves_an_empty_list():
    pid = _make_place()
    th = _create_th(pid)
    _add_route_row(th["id"])
    res = _app_trailheads(pid)
    assert res.status_code == 200, res.text
    assert res.json() == {"trailheads": []}


def test_a_legacy_null_switch_serves_an_empty_list():
    pid = _make_place(trailheads_enabled=True)
    _create_th(pid)
    with main.engine.connect() as conn:
        conn.execute(text("UPDATE places SET trailheads_enabled = NULL WHERE id = :i"),
                     {"i": pid})
        conn.commit()
    assert _app_trailheads(pid).json() == {"trailheads": []}


def test_the_app_gets_the_recommended_trailhead_first_and_a_lean_shape():
    pid = _make_place(trailheads_enabled=True)
    a = _create_th(pid, name="A")
    b = _create_th(pid, name="B", latitude=47.003)
    c = _create_th(pid, name="C", latitude=47.004, is_recommended=True)
    side = _add_route_row(c["id"], name="Side", sort_order=0,
                          elevation_gain_m=None, duration_min=None,
                          path=[[47.12345678, 8.12345678, 512.3], [47.2, 8.2, None]])
    main_route = _add_route_row(c["id"], name="Main", is_primary=True, sort_order=1)
    res = _app_trailheads(pid)
    assert res.status_code == 200, res.text
    ths = res.json()["trailheads"]
    assert [t["id"] for t in ths] == [c["id"], a["id"], b["id"]]
    first = ths[0]
    assert set(first) == {"id", "name", "description", "latitude", "longitude",
                          "is_recommended", "routes"}
    assert first["is_recommended"] is True
    # Primary first, then by sort order.
    assert [r["id"] for r in first["routes"]] == [main_route, side]
    route = first["routes"][1]
    assert set(route) == {"id", "name", "is_primary", "distance_m",
                          "elevation_gain_m", "duration_min", "path"}
    # No height on the wire, 6 dp, and an unknown climb and time stay null.
    assert route["path"] == [[47.123457, 8.123457], [47.2, 8.2]]
    assert all(len(p) == 2 for r in first["routes"] for p in r["path"])
    assert route["elevation_gain_m"] is None
    assert route["duration_min"] is None


def test_a_pending_spot_is_seen_by_its_submitter_only():
    pid = _make_place(status="pending", created_by=OWNER, trailheads_enabled=True)
    _create_th(pid)
    mine = _app_trailheads(pid, email=OWNER)
    assert mine.status_code == 200, mine.text
    assert len(mine.json()["trailheads"]) == 1
    assert _app_trailheads(pid, email=OTHER).status_code == 404
    assert _app_trailheads(pid).status_code == 404


def test_a_rejected_spot_is_a_404():
    pid = _make_place(status="rejected", created_by=OWNER, trailheads_enabled=True)
    assert _app_trailheads(pid, email=OWNER).status_code == 404


def test_a_missing_spot_is_a_404():
    assert _app_trailheads(999999).status_code == 404


def test_an_unreadable_stored_path_costs_only_that_line():
    pid = _make_place(trailheads_enabled=True)
    th = _create_th(pid)
    rid = _add_route_row(th["id"])
    db = main.SessionLocal()
    db.query(main.HikingRoute).filter(main.HikingRoute.id == rid).update(
        {main.HikingRoute.path: "{not json"})
    db.commit()
    db.close()
    res = _app_trailheads(pid)
    assert res.status_code == 200, res.text
    assert res.json()["trailheads"][0]["routes"][0]["path"] == []


def test_a_spot_without_trailheads_still_serves_its_other_routes():
    """Smoke: the new column and tables change nothing for an ordinary spot."""
    pid = _make_place()
    hours = client.get(f"/api/app/places/{pid}/hours")
    assert hours.status_code == 200, hours.text
    assert len(hours.json()["days"]) == 7
    photos = client.get(f"/api/app/places/{pid}/photos")
    assert photos.status_code == 200 and photos.json() == []
    listed = {p["id"]: p for p in client.get("/api/app/places").json()}
    assert listed[pid]["place_name"].startswith("Hill")
    assert _app_trailheads(pid).json() == {"trailheads": []}


# ── B6: check-in is untouched ───────────────────────────────────────────────

def _claim(place_id, lat, lon):
    _ensure_user(OWNER)
    return client.post(f"/api/app/places/{place_id}/visit",
                       json={"user_email": OWNER, "lat": lat, "lon": lon,
                             "accuracy_m": 10.0},
                       headers=_user_headers(OWNER))


def test_a_check_in_at_a_trailhead_a_kilometre_away_is_refused():
    pid = _make_place(trailheads_enabled=True, latitude=56.5, longitude=-4.5)
    # 0.009 deg of latitude is about 1 km south of the summit.
    _create_th(pid, latitude=56.491, longitude=-4.5)
    res = _claim(pid, 56.491, -4.5)
    assert res.status_code == 422, res.text
    assert "get within" in res.json()["detail"]
    db = main.SessionLocal()
    try:
        assert db.query(main.PlaceVisit).count() == 0
    finally:
        db.close()


def test_a_check_in_at_the_spot_still_completes_it():
    pid = _make_place(trailheads_enabled=True, latitude=56.5, longitude=-4.5)
    _create_th(pid, latitude=56.491, longitude=-4.5)
    res = _claim(pid, 56.5, -4.5)
    assert res.status_code == 200, res.text
    assert res.json()["status"] == "completed"
    assert res.json()["points_awarded"] == 10
