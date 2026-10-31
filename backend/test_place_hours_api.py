"""Admin per-weekday place hours (GET/PUT) and the app-facing area search.

Four pieces of new surface had zero coverage before this file:
`get_admin_place_hours`, `update_admin_place_hours`,
`_validate_place_hours_update`, and `app_areas_search`.

Same hazard as test_connect_limits.py: test_itinerary_engine.py imports
`main` bare (no GOYO_DATABASE_URL), so if it collects first it can point
`main` at the real goyo.db before this file ever runs. The guard below only
protects a solo run of this file; running the full suite together must set
GOYO_DATABASE_URL in the shell before invoking pytest so the very first
import of `main` (whichever test module gets there first) never falls back
to the real database.
"""
import itertools
import os
import sys

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                            "_test_place_hours.db")
# Best-effort clean start: remove any leftover file from a previous run of
# THIS module before deciding what database to use. If another test module
# already imported `main` against this same path (e.g. it was preset in the
# shell before pytest started, to protect against test_itinerary_engine.py's
# bare import), the file is already open and can't be removed on Windows --
# that's fine, it just means we're intentionally sharing that database.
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

_ADMIN_EMAIL = "hours_admin@test.com"
_place_seq = itertools.count(1)


def _ensure_admin() -> str:
    """Idempotently create the one admin user these tests authenticate as."""
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(main.User.email == _ADMIN_EMAIL).first():
            db.add(main.User(user_name="hours_admin", email=_ADMIN_EMAIL,
                             password="x", role="Admin", status="Active",
                             joined="2026-01-01"))
            db.commit()
    finally:
        db.close()
    return _ADMIN_EMAIL


def _admin_headers():
    email = _ensure_admin()
    return {"Authorization": f"Bearer {main.create_session_token(email, amr='otp')}"}


def _make_place(**overrides) -> int:
    """A fresh, valid Place row with a unique lat/lon (the table has a
    unique constraint on the pair), returning its id."""
    n = next(_place_seq)
    db = main.SessionLocal()
    try:
        place = main.Place(
            latitude=overrides.pop("latitude", 51.0 + n * 0.01),
            longitude=overrides.pop("longitude", -1.0 + n * 0.01),
            place_name=overrides.pop("place_name", f"Test Place {n}"),
            status=overrides.pop("status", "approved"),
            **overrides,
        )
        db.add(place)
        db.commit()
        db.refresh(place)
        return place.id
    finally:
        db.close()


def _get_hours(place_id):
    return client.get(f"/api/admin/places/{place_id}/hours",
                      headers=_admin_headers())


def _put_hours(place_id, payload):
    return client.put(f"/api/admin/places/{place_id}/hours",
                      json=payload, headers=_admin_headers())


# ── Round trip ───────────────────────────────────────────────────────────────

def test_full_week_round_trip_preserves_overnight_window_and_closed_day():
    place_id = _make_place()

    payload = {
        "last_admission_minutes": 30,
        "hours": [
            {"weekday": 0, "opens": None, "closes": None, "closed": True},
            {"weekday": 1, "opens": "09:00", "closes": "17:00", "closed": False},
            {"weekday": 2, "opens": "09:00", "closes": "17:00", "closed": False},
            {"weekday": 3, "opens": "09:00", "closes": "17:00", "closed": False},
            {"weekday": 4, "opens": "09:00", "closes": "17:00", "closed": False},
            # Overnight window: closes before it opens on the clock, which
            # is legitimate (a bar open 22:00-02:00) and must not be swapped.
            {"weekday": 5, "opens": "22:00", "closes": "02:00", "closed": False},
            {"weekday": 6, "opens": "10:00", "closes": "16:00", "closed": False},
        ],
    }
    put_resp = _put_hours(place_id, payload)
    assert put_resp.status_code == 200, put_resp.text
    assert len(put_resp.json()["hours"]) == 7

    get_resp = _get_hours(place_id)
    assert get_resp.status_code == 200
    body = get_resp.json()
    assert body["last_admission_minutes"] == 30

    by_weekday = {h["weekday"]: h for h in body["hours"]}
    assert set(by_weekday) == set(range(7)), "all seven weekdays must come back"

    monday = by_weekday[0]
    assert monday["closed"] is True
    assert monday["opens"] is None and monday["closes"] is None

    saturday = by_weekday[5]
    assert saturday["closed"] is False
    assert saturday["opens"] == "22:00"
    assert saturday["closes"] == "02:00", \
        "an overnight window must survive the round trip unswapped"


# ── GET with no rows / 404s ──────────────────────────────────────────────────

def test_get_with_no_rows_synthesizes_seven_empty_weekdays():
    place_id = _make_place()

    resp = _get_hours(place_id)
    assert resp.status_code == 200
    body = resp.json()
    assert body["last_admission_minutes"] is None
    assert len(body["hours"]) == 7
    assert sorted(h["weekday"] for h in body["hours"]) == list(range(7))
    for h in body["hours"]:
        assert h["opens"] is None
        assert h["closes"] is None
        assert h["closed"] is False


def test_get_404_for_missing_place():
    resp = _get_hours(999999)
    assert resp.status_code == 404


def test_put_404_for_missing_place():
    resp = _put_hours(999999, {"hours": []})
    assert resp.status_code == 404


# ── Validation rejections (400) ──────────────────────────────────────────────

def test_weekday_out_of_range_is_rejected():
    place_id = _make_place()
    resp = _put_hours(place_id, {"hours": [{"weekday": 7}]})
    assert resp.status_code == 400


def test_duplicate_weekday_is_rejected():
    place_id = _make_place()
    resp = _put_hours(place_id, {"hours": [
        {"weekday": 2, "opens": "09:00", "closes": "17:00", "closed": False},
        {"weekday": 2, "closed": True},
    ]})
    assert resp.status_code == 400


def test_malformed_opens_is_rejected():
    place_id = _make_place()
    resp = _put_hours(place_id, {"hours": [
        {"weekday": 3, "opens": "25:99", "closes": "10:00", "closed": False},
    ]})
    assert resp.status_code == 400


def test_half_window_is_rejected():
    """opens set, closes null, and the day isn't marked closed -- half a
    window isn't a window."""
    place_id = _make_place()
    resp = _put_hours(place_id, {"hours": [
        {"weekday": 4, "opens": "09:00", "closes": None, "closed": False},
    ]})
    assert resp.status_code == 400


def test_last_admission_minutes_negative_is_rejected():
    place_id = _make_place()
    resp = _put_hours(place_id, {"last_admission_minutes": -1, "hours": []})
    assert resp.status_code == 400


def test_last_admission_minutes_over_1440_is_rejected():
    place_id = _make_place()
    resp = _put_hours(place_id, {"last_admission_minutes": 1441, "hours": []})
    assert resp.status_code == 400


def test_overnight_window_closes_before_opens_is_accepted():
    """The one thing validation must NOT reject: closes <= opens is a
    legitimate crossing-midnight window, not a data-entry mistake."""
    place_id = _make_place()
    resp = _put_hours(place_id, {"hours": [
        {"weekday": 5, "opens": "22:00", "closes": "02:00", "closed": False},
    ]})
    assert resp.status_code == 200, resp.text


# ── Hardening: a closed day must never keep stale times ──────────────────────

def test_closed_day_with_times_is_stored_as_null_not_the_submitted_times():
    """The admin UI already nulls opens/closes before sending closed:true,
    but another API client isn't obliged to -- the server must not trust
    times sent alongside closed:true and persist them anyway."""
    place_id = _make_place()
    resp = _put_hours(place_id, {"hours": [
        {"weekday": 0, "opens": "09:00", "closes": "17:00", "closed": True},
    ]})
    assert resp.status_code == 200, resp.text
    monday = next(h for h in resp.json()["hours"] if h["weekday"] == 0)
    assert monday["closed"] is True
    assert monday["opens"] is None
    assert monday["closes"] is None

    # Not just the echoed response -- what actually landed in the row.
    get_body = _get_hours(place_id).json()
    monday2 = next(h for h in get_body["hours"] if h["weekday"] == 0)
    assert monday2["opens"] is None
    assert monday2["closes"] is None


# ── app_areas_search ─────────────────────────────────────────────────────────

def test_area_search_rejects_a_one_character_query():
    resp = client.get("/api/app/areas/search", params={"q": "e"})
    assert resp.status_code == 400


def test_area_search_with_no_candidates_returns_empty_areas(monkeypatch):
    monkeypatch.setattr(main, "geocode_area_candidates", lambda q: [])
    resp = client.get("/api/app/areas/search", params={"q": "Nowhereland"})
    assert resp.status_code == 200
    assert resp.json() == {"areas": []}


def test_area_search_skips_the_polygon_fetch_when_bbox_has_no_approved_places(
        monkeypatch):
    """Cost control: fetch_area_polygon is a live network call and must only
    be paid for once the cheap bbox prefilter found something worth
    checking precisely."""
    def _must_not_be_called(osm_type, osm_id):
        raise AssertionError(
            "fetch_area_polygon must not be called when the bbox prefilter "
            "found no approved places")

    monkeypatch.setattr(main, "fetch_area_polygon", _must_not_be_called)
    # A bbox far from every place these tests create (which all sit near
    # lat 51 / lon -1).
    monkeypatch.setattr(main, "geocode_area_candidates", lambda q: [{
        "lat": 89.0, "lon": 179.0, "name": "Empty Area",
        "bbox": (88.9, 89.1, 178.9, 179.1),
        "osm_type": "relation", "osm_id": 999999,
    }])

    resp = client.get("/api/app/areas/search", params={"q": "Empty Area"})
    assert resp.status_code == 200
    body = resp.json()
    assert len(body["areas"]) == 1
    assert body["areas"][0]["spot_count"] == 0
