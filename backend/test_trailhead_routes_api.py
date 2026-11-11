"""Hiking routes under a trailhead: admin CRUD, the two previews, and the
network seam they share.

Every route's distance, climb and time come from trails.summary.summarise,
whichever way the path was made. The network (Open-Meteo for heights,
Overpass for the OSM import) arrives through main._trails_http_get, which
every test here replaces with a fake: nothing in this file touches the
internet.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import io
import itertools
import json
import os
import sys
import urllib.parse

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_trailhead_routes_api.db")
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
from sqlalchemy import text  # noqa: E402
from trails.osm_path import UNREACHABLE_REASON  # noqa: E402
from trails.summary import summarise  # noqa: E402
from trails.timing import hike_minutes  # noqa: E402

client = TestClient(main.app)

ADMIN = "trail_routes_admin@test.com"
TRAVELLER = "trail_routes_user@example.com"
_seq = itertools.count(1)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


class FakeNet:
    """Stands in for _trails_http_get. Heights rise with latitude (50 m per
    0.001 deg), so a walk north from the trailhead to the spot climbs."""

    def __init__(self, dem=True, osm=None):
        self.dem = dem
        self.osm = osm
        self.calls = []

    def __call__(self, url, *, params=None, data=None, timeout=None):
        self.calls.append({"url": url, "params": params, "data": data,
                           "timeout": timeout})
        if "open-meteo" in url:
            if not self.dem:
                return None
            lats = [float(v) for v in params["latitude"].split(",")]
            return {"elevation": [round(100 + (lat - BASE_LAT) * 50_000, 1)
                                  for lat in lats]}
        return self.osm

    @property
    def dem_calls(self):
        return [c for c in self.calls if "open-meteo" in c["url"]]


BASE_LAT = 46.5


@pytest.fixture
def net(monkeypatch):
    fake = FakeNet()
    monkeypatch.setattr(main, "_trails_http_get", fake)
    return fake


def _wipe():
    db = main.SessionLocal()
    for model in (main.HikingRoute, main.Trailhead, main.Place):
        db.query(model).delete()
    db.query(main.User).filter(main.User.email == TRAVELLER).delete()
    db.commit()
    db.close()
    main.AccessGuardMiddleware._auth_hits.clear()


@pytest.fixture(autouse=True)
def _clean(monkeypatch):
    _wipe()
    # A test that forgets `net` still never reaches the internet.
    monkeypatch.setattr(main, "_trails_http_get", lambda url, **kw: None)
    yield
    _wipe()


def _ensure_user(email, role):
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
    _ensure_user(ADMIN, "Admin")
    return {"Authorization": f"Bearer {main.create_session_token(ADMIN, amr='otp')}"}


def _spot_and_trailhead():
    """A spot and a trailhead about 445 m south of it, returned as ids and
    the two coordinates."""
    n = next(_seq)
    spot = (BASE_LAT + n * 0.05, 9.0 + n * 0.05)
    start = (spot[0] - 0.004, spot[1])
    db = main.SessionLocal()
    try:
        place = main.Place(place_name=f"Peak {n}", latitude=spot[0],
                           longitude=spot[1], status="approved",
                           trailheads_enabled=True)
        db.add(place)
        db.commit()
        th = main.Trailhead(place_id=place.id, name="Car park", latitude=start[0],
                            longitude=start[1], is_recommended=True, sort_order=0)
        db.add(th)
        db.commit()
        return place.id, th.id, start, spot
    finally:
        db.close()


def _line(a, b, n=20, ele=None):
    """n points from a to b, each [lat, lon, ele]."""
    pts = []
    for i in range(n):
        t = i / (n - 1)
        lat = a[0] + (b[0] - a[0]) * t
        lon = a[1] + (b[1] - a[1]) * t
        pts.append([lat, lon, None if ele is None else ele(lat)])
    return pts


def _create(trailhead_id, points, **extra):
    body = {"name": "Main path", "source": "pasted", "terrain": "normal",
            "points": points, "is_primary": False}
    body.update(extra)
    return client.post(f"/api/admin/trailheads/{trailhead_id}/routes",
                       json=body, headers=_admin_headers())


def _route_rows():
    db = main.SessionLocal()
    try:
        return db.query(main.HikingRoute).order_by(main.HikingRoute.id).all()
    finally:
        db.close()


def _coords(place_id):
    with main.engine.connect() as conn:
        return tuple(conn.execute(
            text("SELECT latitude, longitude FROM places WHERE id = :i"),
            {"i": place_id}).one())


def _raw(method, url, body):
    return client.request(method, url,
                          headers={**_admin_headers(), "Content-Type": "application/json"},
                          content=json.dumps(body, allow_nan=True))


# ── create ───────────────────────────────────────────────────────────────────

def test_a_route_is_stored_with_its_distance_climb_and_time(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    points = _line(start, spot)
    res = _create(tid, points)
    assert res.status_code == 200, res.text
    out = res.json()

    expected = summarise([tuple(p) for p in points], "normal", FakeNet())
    assert out["distance_m"] == expected["distance_m"]
    assert 430 <= out["distance_m"] <= 460
    assert out["elevation_gain_m"] == expected["elevation_gain_m"]
    assert 190 <= out["elevation_gain_m"] <= 210
    assert out["duration_min"] == expected["duration_min"]
    assert out["path"] == expected["path"]
    assert set(out) == {"id", "trailhead_id", "name", "source", "terrain",
                        "is_primary", "sort_order", "path", "distance_m",
                        "elevation_gain_m", "duration_min"}
    assert out["source"] == "pasted"
    assert out["trailhead_id"] == tid
    # The first route on a trailhead is its primary one.
    assert out["is_primary"] is True

    row = _route_rows()[0]
    assert json.loads(row.path) == expected["path"]
    assert (row.distance_m, row.elevation_gain_m, row.duration_min) == (
        out["distance_m"], out["elevation_gain_m"], out["duration_min"])


def test_a_gpx_with_its_own_heights_is_never_sent_for_a_lookup(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    points = _line(start, spot, ele=lambda lat: 300.0 + (lat - start[0]) * 25_000)
    res = _create(tid, points, source="gpx")
    assert res.status_code == 200, res.text
    assert net.dem_calls == []
    assert 95 <= res.json()["elevation_gain_m"] <= 105


def test_with_the_terrain_data_down_the_route_saves_without_climb_or_time(net):
    net.dem = False
    _pid, tid, start, spot = _spot_and_trailhead()
    res = _create(tid, _line(start, spot))
    assert res.status_code == 200, res.text
    out = res.json()
    assert out["distance_m"] > 0
    assert out["elevation_gain_m"] is None
    assert out["duration_min"] is None
    assert _route_rows()[0].duration_min is None


def test_an_unknown_terrain_is_stored_as_normal(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    res = _create(tid, _line(start, spot), terrain="lava")
    assert res.status_code == 200, res.text
    assert res.json()["terrain"] == "normal"


def test_making_a_route_primary_is_exclusive_within_its_trailhead(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    _pid2, other_tid, start2, spot2 = _spot_and_trailhead()
    other = _create(other_tid, _line(start2, spot2)).json()
    a = _create(tid, _line(start, spot)).json()
    b = _create(tid, _line(start, spot), name="B", is_primary=True).json()
    flags = {r.id: r.is_primary for r in _route_rows()}
    assert flags == {other["id"]: True, a["id"]: False, b["id"]: True}

    res = client.put(f"/api/admin/routes/{a['id']}", json={"is_primary": True},
                     headers=_admin_headers())
    assert res.status_code == 200, res.text
    flags = {r.id: r.is_primary for r in _route_rows()}
    assert flags == {other["id"]: True, a["id"]: True, b["id"]: False}


# ── update ───────────────────────────────────────────────────────────────────

def test_a_terrain_change_re_times_the_route_without_a_lookup(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    made = _create(tid, _line(start, spot)).json()
    net.calls.clear()
    res = client.put(f"/api/admin/routes/{made['id']}", json={"terrain": "rough"},
                     headers=_admin_headers())
    assert res.status_code == 200, res.text
    out = res.json()
    assert out["terrain"] == "rough"
    assert out["duration_min"] == hike_minutes(made["distance_m"],
                                               made["elevation_gain_m"], "rough")
    assert out["duration_min"] > made["duration_min"]
    assert out["path"] == made["path"]
    assert net.calls == []


def test_a_terrain_change_on_a_route_without_a_climb_stays_untimed(net):
    net.dem = False
    _pid, tid, start, spot = _spot_and_trailhead()
    made = _create(tid, _line(start, spot)).json()
    res = client.put(f"/api/admin/routes/{made['id']}", json={"terrain": "very_rough"},
                     headers=_admin_headers())
    assert res.json()["duration_min"] is None


def test_new_points_are_re_summarised(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    made = _create(tid, _line(start, spot)).json()
    # A detour twice as far east before turning to the spot.
    detour = _line(start, (start[0], start[1] + 0.006), 10) + _line(
        (start[0], start[1] + 0.006), spot, 10)
    res = client.put(f"/api/admin/routes/{made['id']}",
                     json={"points": detour, "terrain": "rough"},
                     headers=_admin_headers())
    assert res.status_code == 200, res.text
    out = res.json()
    expected = summarise([tuple(p) for p in detour], "rough", FakeNet())
    assert out["distance_m"] == expected["distance_m"] > made["distance_m"]
    assert out["duration_min"] == expected["duration_min"]
    assert out["path"] == expected["path"]


def test_the_source_is_written_only_when_sent(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    made = _create(tid, _line(start, spot), source="drawn").json()
    res = client.put(f"/api/admin/routes/{made['id']}", json={"name": "Renamed"},
                     headers=_admin_headers())
    assert res.json()["source"] == "drawn"
    assert res.json()["name"] == "Renamed"
    res = client.put(f"/api/admin/routes/{made['id']}",
                     json={"source": "gpx", "points": _line(start, spot, 30)},
                     headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert res.json()["source"] == "gpx"
    assert _route_rows()[0].source == "gpx"


def test_an_unknown_source_is_a_422(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    made = _create(tid, _line(start, spot)).json()
    res = client.put(f"/api/admin/routes/{made['id']}", json={"source": "strava"},
                     headers=_admin_headers())
    assert res.status_code == 422, res.text
    assert _create(tid, _line(start, spot), source="strava").status_code == 422


def test_an_explicit_null_on_update_changes_nothing(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    made = _create(tid, _line(start, spot)).json()
    res = client.put(f"/api/admin/routes/{made['id']}",
                     json={"name": None, "points": None, "terrain": None,
                           "source": None, "is_primary": None},
                     headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert res.json() == made


# ── delete ───────────────────────────────────────────────────────────────────

def test_deleting_the_primary_route_promotes_the_next(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    a = _create(tid, _line(start, spot)).json()
    b = _create(tid, _line(start, spot), name="B").json()
    res = client.delete(f"/api/admin/routes/{a['id']}", headers=_admin_headers())
    assert res.status_code == 200, res.text
    rows = _route_rows()
    assert [(r.id, r.is_primary) for r in rows] == [(b["id"], True)]


# ── previews ─────────────────────────────────────────────────────────────────

def test_a_preview_returns_the_summary_and_writes_no_row(net):
    _pid, _tid, start, spot = _spot_and_trailhead()
    points = _line(start, spot)
    res = client.post("/api/admin/routes/preview",
                      json={"points": points, "terrain": "rough"},
                      headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert res.json() == summarise([tuple(p) for p in points], "rough", FakeNet())
    assert res.json()["elevation_source"] == "dem"
    assert _route_rows() == []


def _osm_fixture(start, spot, connected=True):
    """A footway from the trailhead to the spot through a midpoint; when not
    connected, the second half is a separate way that never meets the first."""
    mid = ((start[0] + spot[0]) / 2, start[1] + 0.0005)
    nodes = [(1, start), (2, mid), (3, (mid[0] + 0.0003, mid[1])), (4, spot)]
    elements = [{"type": "node", "id": i, "lat": c[0], "lon": c[1]} for i, c in nodes]
    if connected:
        elements.append({"type": "way", "id": 10, "nodes": [1, 2, 3, 4],
                         "tags": {"highway": "footway"}})
    else:
        elements += [{"type": "way", "id": 10, "nodes": [1, 2],
                      "tags": {"highway": "footway"}},
                     {"type": "way", "id": 11, "nodes": [3, 4],
                      "tags": {"highway": "footway"}}]
    return {"elements": elements}


def test_the_osm_preview_returns_the_mapped_path(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    net.osm = _osm_fixture(start, spot)
    res = client.post(f"/api/admin/trailheads/{tid}/routes/osm-preview",
                      headers=_admin_headers())
    assert res.status_code == 200, res.text
    out = res.json()
    assert "reason" not in out
    assert out["path"][0][:2] == [round(start[0], 7), round(start[1], 7)]
    assert out["path"][-1][:2] == [round(spot[0], 7), round(spot[1], 7)]
    assert len(out["path"]) >= 3          # it went through the mapped midpoint
    assert out["elevation_gain_m"] is not None
    assert out["terrain"] == "normal"
    # Overpass is asked by POSTed form data, as the planner asks it.
    overpass = [c for c in net.calls if "open-meteo" not in c["url"]]
    assert overpass and "data" in overpass[0]["data"]
    assert _route_rows() == []


def test_the_osm_preview_hands_back_the_points_it_measured(net):
    # The stored path is simplified, and a simplified line is shorter: a
    # dashboard that saved `path` would store a shorter distance than the
    # preview showed. `points` is the unsimplified line, ready to POST.
    from trails.osm_path import find_path
    _pid, tid, start, spot = _spot_and_trailhead()
    net.osm = _osm_fixture(start, spot)
    out = client.post(f"/api/admin/trailheads/{tid}/routes/osm-preview",
                      headers=_admin_headers()).json()
    found = find_path(net.osm, start, spot)
    assert out["points"] == [[round(p[0], 7), round(p[1], 7), None]
                             for p in found.points]
    again = client.post("/api/admin/routes/preview",
                        json={"points": out["points"], "terrain": out["terrain"]},
                        headers=_admin_headers())
    assert again.status_code == 200, again.text
    assert again.json()["distance_m"] == out["distance_m"]
    assert again.json()["path"] == out["path"]


def test_the_osm_preview_names_why_when_nothing_connects(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    net.osm = _osm_fixture(start, spot, connected=False)
    res = client.post(f"/api/admin/trailheads/{tid}/routes/osm-preview",
                      headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert res.json() == {"reason": "No mapped footpath connects the trailhead to the spot"}


def test_the_osm_preview_says_when_openstreetmap_cannot_be_reached(net):
    _pid, tid, _start, _spot = _spot_and_trailhead()
    net.osm = None
    res = client.post(f"/api/admin/trailheads/{tid}/routes/osm-preview",
                      headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert res.json() == {"reason": UNREACHABLE_REASON}


# ── what a request may carry ─────────────────────────────────────────────────

def test_one_point_is_not_a_route(net):
    _pid, tid, start, _spot = _spot_and_trailhead()
    assert _create(tid, [[start[0], start[1], None]]).status_code == 422
    res = client.post("/api/admin/routes/preview",
                      json={"points": [[start[0], start[1], None]]},
                      headers=_admin_headers())
    assert res.status_code == 422


def test_more_than_20000_points_is_a_422(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    points = _line(start, spot, n=20_001)
    res = client.post("/api/admin/routes/preview", json={"points": points},
                      headers=_admin_headers())
    assert res.status_code == 422
    assert net.calls == []


def test_a_refused_long_route_is_not_echoed_back(net):
    # The 422 used to repeat every refused input: the whole 20,001-point
    # list, about 1 MB back to an admin who only needs the field and why.
    _pid, tid, start, spot = _spot_and_trailhead()
    points = _line(start, spot, n=20_001)
    res = client.post(f"/api/admin/trailheads/{tid}/routes",
                      json={"name": "x", "source": "pasted", "points": points},
                      headers=_admin_headers())
    assert res.status_code == 422
    assert len(res.content) < 10_000
    detail = res.json()["detail"]
    assert any(e["loc"][-1] == "points" and e["type"] == "too_long" for e in detail)
    assert any(e.get("input") == "<list of 20001 items>" for e in detail)


def test_a_missing_field_does_not_echo_the_whole_body_either(net):
    # A missing field's `input` is the whole body, points and all.
    _pid, tid, start, spot = _spot_and_trailhead()
    res = client.post(f"/api/admin/trailheads/{tid}/routes",
                      json={"source": "pasted", "points": _line(start, spot, n=5_000)},
                      headers=_admin_headers())
    assert res.status_code == 422
    assert len(res.content) < 10_000
    assert any(e["loc"][-1] == "name" for e in res.json()["detail"])


def test_20000_points_fit_the_json_body_cap_and_are_accepted(net):
    """The dashboard sends full-precision doubles; 20,000 of them must still
    fit the 2 MB JSON cap, or the cap and the limit disagree."""
    _pid, tid, start, spot = _spot_and_trailhead()
    points = [[p[0] + 1e-13, p[1] - 1e-13, 123.45678901234]
              for p in _line(start, spot, n=20_000)]
    body = json.dumps({"points": points, "terrain": "normal"})
    assert len(body) < main.MAX_JSON_BODY_BYTES
    res = client.post("/api/admin/routes/preview", json={"points": points},
                      headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert len(res.json()["path"]) <= 2000


@pytest.mark.parametrize("bad", [
    [float("nan"), 9.0, None], [46.5, float("inf"), None], [46.5, 9.0, float("nan")],
    [91.0, 9.0, None], ["NaN", 9.0, None]])
def test_a_point_that_is_not_real_is_a_422_not_a_500(net, bad):
    _pid, tid, start, spot = _spot_and_trailhead()
    points = _line(start, spot)
    points[3] = bad
    res = _raw("POST", f"/api/admin/trailheads/{tid}/routes",
               {"name": "x", "source": "pasted", "points": points})
    assert res.status_code == 422, res.text
    res = _raw("POST", "/api/admin/routes/preview", {"points": points})
    assert res.status_code == 422, res.text
    assert _route_rows() == []


def test_every_route_operation_leaves_the_spots_coordinates_byte_identical(net):
    pid, tid, start, spot = _spot_and_trailhead()
    before = _coords(pid)
    net.osm = _osm_fixture(start, spot)
    client.post(f"/api/admin/trailheads/{tid}/routes/osm-preview",
                headers=_admin_headers())
    client.post("/api/admin/routes/preview", json={"points": _line(start, spot)},
                headers=_admin_headers())
    made = _create(tid, _line(start, spot)).json()
    client.put(f"/api/admin/routes/{made['id']}",
               json={"terrain": "rough", "points": _line(start, spot, 7)},
               headers=_admin_headers())
    client.delete(f"/api/admin/routes/{made['id']}", headers=_admin_headers())
    assert _coords(pid) == before


def test_a_missing_trailhead_or_route_is_a_404(net):
    h = _admin_headers()
    pts = _line((46.0, 9.0), (46.001, 9.0))
    assert client.post("/api/admin/trailheads/999999/routes",
                       json={"name": "x", "source": "drawn", "points": pts},
                       headers=h).status_code == 404
    assert client.post("/api/admin/trailheads/999999/routes/osm-preview",
                       headers=h).status_code == 404
    assert client.put("/api/admin/routes/999999", json={"name": "x"},
                      headers=h).status_code == 404
    assert client.delete("/api/admin/routes/999999", headers=h).status_code == 404


def test_a_non_admin_is_refused(net):
    _ensure_user(TRAVELLER, "User")
    _pid, tid, start, spot = _spot_and_trailhead()
    traveller = {"Authorization": f"Bearer {main.create_session_token(TRAVELLER)}"}
    for headers in ({}, traveller):
        assert client.post("/api/admin/routes/preview",
                           json={"points": _line(start, spot)},
                           headers=headers).status_code in (401, 403)
        assert client.post(f"/api/admin/trailheads/{tid}/routes/osm-preview",
                           headers=headers).status_code in (401, 403)
    assert net.calls == []


def test_each_route_change_is_audited(net):
    _pid, tid, start, spot = _spot_and_trailhead()
    made = _create(tid, _line(start, spot)).json()
    client.put(f"/api/admin/routes/{made['id']}", json={"name": "Renamed"},
               headers=_admin_headers())
    client.delete(f"/api/admin/routes/{made['id']}", headers=_admin_headers())
    db = main.SessionLocal()
    try:
        actions = {a for (a,) in db.query(main.AuditLog.action).filter(
            main.AuditLog.action.like("hiking_route_%")).all()}
    finally:
        db.close()
    assert actions == {"hiking_route_create", "hiking_route_update",
                       "hiking_route_delete"}


# ── the network seam ─────────────────────────────────────────────────────────

# The real seam, kept before the autouse fixture swaps it for a fake.
_REAL_SEAM = main._trails_http_get


class _Resp(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


def _capture(monkeypatch, body=b'{"ok": 1}', raises=None):
    seen = []

    def fake_urlopen(req, timeout=None):
        seen.append((req, timeout))
        if raises:
            raise raises
        return _Resp(body)

    monkeypatch.setattr(main.urllib.request, "urlopen", fake_urlopen)
    return seen


def test_the_seam_posts_overpass_queries_as_form_data(monkeypatch):
    seen = _capture(monkeypatch)
    assert _REAL_SEAM("https://overpass.example/api",
                      data={"data": "[out:json];"}, timeout=20) == {"ok": 1}
    req, timeout = seen[0]
    assert req.get_method() == "POST"
    assert urllib.parse.parse_qs(req.data.decode()) == {"data": ["[out:json];"]}
    assert req.get_header("User-agent", "").startswith("GoYo-App/")
    assert timeout == 20


def test_the_seam_gets_open_meteo_with_query_params(monkeypatch):
    seen = _capture(monkeypatch)
    _REAL_SEAM("https://api.open-meteo.com/v1/elevation",
               params={"latitude": "1.5,2.5", "longitude": "3,4"},
               timeout=10)
    req, timeout = seen[0]
    assert req.get_method() == "GET"
    query = urllib.parse.parse_qs(urllib.parse.urlsplit(req.full_url).query)
    assert query == {"latitude": ["1.5,2.5"], "longitude": ["3,4"]}
    assert timeout == 10


@pytest.mark.parametrize("body,raises", [
    (b"", OSError("timed out")), (b"not json", None), (b"[1, 2]", None)])
def test_the_seam_turns_every_failure_into_none(monkeypatch, body, raises):
    _capture(monkeypatch, body=body, raises=raises)
    assert _REAL_SEAM("https://x.example", params={}, timeout=5) is None
