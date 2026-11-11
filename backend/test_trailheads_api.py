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
