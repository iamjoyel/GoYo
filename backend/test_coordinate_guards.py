"""Coordinates and GPS accuracy must be real numbers on the map before any
distance is worked out from them.

Security report 2026-11-09: a check-in (POST /api/app/places/{id}/visit) took
`lat`, `lon` and `accuracy_m` as bare floats, and a bare float accepts NaN,
"NaN" and Infinity. A NaN coordinate makes the haversine distance NaN, and
`NaN > radius` is False, so the presence check, the GPS-accuracy check and the
impossible-travel check all passed. Anyone could complete any spot (XP and
coins) from anywhere.

Now the request schemas refuse non-finite or out-of-range coordinates and
non-finite or negative accuracy with a 422, and the check-in comparisons fail
closed, so a NaN that reaches them some other way is a refusal.

The same bare floats fed two other distance checks: the 100 m spacing rule on
a place submission, and the Connect home, which every other traveller's
Discover and Nearby measure to.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import json
import os
import sys
from datetime import datetime, timedelta

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_coordinate_guards.db")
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
from starlette.requests import Request  # noqa: E402

client = TestClient(main.app)

ANN = "ann.coords@example.com"
LAT, LON = 51.5000, -0.0700          # the spot under test
NAN = float("nan")
INF = float("inf")

# Every way a coordinate can fail to be a place on Earth. JSON has no NaN or
# Infinity, but Python's json module (and so Starlette's request parser) reads
# both literals, and Pydantic's lax float also reads them as strings.
BAD_LAT = [NAN, "NaN", "nan", INF, -INF, "Infinity", "-inf", 90.0001, -90.5, 1e9]
BAD_LON = [NAN, "NaN", INF, -INF, "inf", 180.0001, -180.5, 1e9]
BAD_ACCURACY = [NAN, "NaN", INF, "Infinity", -1.0, -0.001]


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _wipe():
    db = main.SessionLocal()
    # Wallets too: they belong to the accounts deleted here, and an orphan
    # would hold its address against the next account at that address.
    for model in (main.PlaceVisit, main.ConnectProfile, main.UserCoin, main.Place,
                  main.User):
        db.query(model).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    main.AccessGuardMiddleware._auth_hits.clear()
    db = main.SessionLocal()
    db.add(main.User(user_name="ann", email=ANN, password="x", role="User",
                     status="Active", joined="2026-01-01"))
    db.commit()
    db.close()
    yield
    _wipe()          # the CI run shares one database across files: leave no rows behind


def _auth():
    return {"Authorization": f"Bearer {main.create_session_token(ANN)}",
            "Content-Type": "application/json"}


def _raw(method, url, body):
    # json.dumps writes NaN / Infinity / -Infinity literals, which is exactly
    # what an attacker sends; TestClient's json= would do the same, but say it.
    return client.request(method, url, headers=_auth(),
                          content=json.dumps(body, allow_nan=True))


def _place(name="Tower Bridge", lat=LAT, lon=LON):
    db = main.SessionLocal()
    p = main.Place(place_name=name, latitude=lat, longitude=lon,
                   description="x", rating=0, num_ratings=0, status="approved",
                   created_at="2026-01-01", created_by="admin@goyo.com")
    db.add(p)
    db.commit()
    pid = p.id
    db.close()
    return pid


def _visits():
    db = main.SessionLocal()
    try:
        return db.query(main.PlaceVisit).filter(
            main.PlaceVisit.user_email == ANN).count()
    finally:
        db.close()


def _claim(place_id, **fields):
    body = {"user_email": ANN, "lat": LAT, "lon": LON, "accuracy_m": 10.0}
    body.update(fields)
    return _raw("POST", f"/api/app/places/{place_id}/visit", body)


# ── check-in: the reported bypass ────────────────────────────────────────────

def test_a_real_check_in_at_the_spot_still_completes():
    pid = _place()
    res = _claim(pid)
    assert res.status_code == 200, res.text
    assert res.json()["status"] == "completed"
    assert _visits() == 1


def test_a_check_in_without_accuracy_still_completes():
    pid = _place()
    res = _claim(pid, accuracy_m=None)
    assert res.status_code == 200, res.text


def test_the_reported_bug_nan_coordinates_far_from_the_spot():
    """The report's reproduction: NaN for both coordinates completed the spot."""
    pid = _place()
    res = _claim(pid, lat=NAN, lon=NAN)
    assert res.status_code == 422, res.text
    assert _visits() == 0


def test_the_refusal_is_a_readable_422_not_a_500():
    """FastAPI's stock 422 echoes the refused input, and JSON has no NaN:
    encoding the refusal itself used to raise, turning it into a 500."""
    pid = _place()
    res = _claim(pid, lat=NAN, lon=INF)
    assert res.status_code == 422
    errors = res.json()["detail"]          # parses: the body is strict JSON
    assert {tuple(e["loc"]) for e in errors} == {("body", "lat"), ("body", "lon")}
    assert {e["input"] for e in errors} == {"nan", "inf"}
    assert "NaN" not in res.text and "Infinity" not in res.text


@pytest.mark.parametrize("bad", BAD_LAT, ids=repr)
def test_check_in_refuses_a_latitude_that_is_not_on_earth(bad):
    pid = _place()
    res = _claim(pid, lat=bad)
    assert res.status_code == 422, res.text
    assert _visits() == 0


@pytest.mark.parametrize("bad", BAD_LON, ids=repr)
def test_check_in_refuses_a_longitude_that_is_not_on_earth(bad):
    pid = _place()
    res = _claim(pid, lon=bad)
    assert res.status_code == 422, res.text
    assert _visits() == 0


@pytest.mark.parametrize("bad", BAD_ACCURACY, ids=repr)
def test_check_in_refuses_an_accuracy_that_is_not_a_distance(bad):
    pid = _place()
    res = _claim(pid, accuracy_m=bad)
    assert res.status_code == 422, res.text
    assert _visits() == 0


def test_the_edges_of_the_map_and_a_perfect_fix_are_valid_input():
    """The bounds are inclusive, and 0 m accuracy is a real (if lucky) fix."""
    for lat, lon in ((90, 180), (-90, -180), (0, 0)):
        claim = main.VisitClaimSchema(user_email=ANN, lat=lat, lon=lon,
                                      accuracy_m=0)
        assert (claim.lat, claim.lon, claim.accuracy_m) == (lat, lon, 0)


# ── check-in: the comparisons fail closed ────────────────────────────────────
# The schema stops NaN at the door. These cover a NaN that arrives from the
# other side of the comparison: a stored place or an earlier stored visit
# (Postgres keeps NaN in a float column; SQLite would turn it into NULL, so
# the distance helper is patched to hand one back instead).

def test_a_nan_distance_to_the_spot_is_a_refusal(monkeypatch):
    pid = _place()
    monkeypatch.setattr(main, "calculate_haversine_km", lambda *a: NAN)
    res = _claim(pid)
    assert res.status_code == 422, res.text
    assert _visits() == 0


def test_a_nan_travel_speed_is_a_refusal(monkeypatch):
    first = _place("First Spot")
    second = _place("Second Spot", lat=LAT + 0.0001)
    db = main.SessionLocal()
    db.add(main.PlaceVisit(
        user_email=ANN, place_id=first, lat=LAT, lon=LON, points_awarded=10,
        user_id=main._account_id(db, ANN), owner_state="owned",
        visited_at=(datetime.utcnow() - timedelta(hours=1)).isoformat()))
    db.commit()
    db.close()
    real = main.calculate_haversine_km

    def distance(lat1, lon1, lat2, lon2):
        # NaN only for the leg that starts at the previous visit (LAT, LON);
        # the presence leg starts at the claim (LAT + 0.0001) and stays real.
        return NAN if (lat1, lon1) == (LAT, LON) else real(lat1, lon1, lat2, lon2)
    monkeypatch.setattr(main, "calculate_haversine_km", distance)
    res = _claim(second, lat=LAT + 0.0001)
    assert res.status_code == 422, res.text
    assert "speed" in res.json()["detail"].lower()
    assert _visits() == 1


def test_a_nan_accuracy_that_skips_the_schema_is_a_refusal():
    """model_construct skips validation: the route itself must not read NaN
    as 'accurate enough'."""
    pid = _place()
    token = main.create_session_token(ANN)
    request = Request({
        "type": "http", "method": "POST", "path": f"/api/app/places/{pid}/visit",
        "headers": [(b"authorization", f"Bearer {token}".encode())],
        "client": ("127.0.0.1", 1), "query_string": b"",
    })
    claim = main.VisitClaimSchema.model_construct(
        user_email=ANN, lat=LAT, lon=LON, accuracy_m=NAN, captured_at=None)
    db = main.SessionLocal()
    try:
        with pytest.raises(main.HTTPException) as refused:
            main.claim_place_visit(pid, claim, request, db)
    finally:
        db.close()
    assert refused.value.status_code == 422
    assert _visits() == 0


# ── place submission: the 100 m spacing rule ─────────────────────────────────

def _submit(lat, lon, name="Quiet Bench"):
    return _raw("POST", "/api/app/places", {
        "place_name": name, "latitude": lat, "longitude": lon,
        "description": "A bench.", "created_by": ANN})


def _place_count():
    db = main.SessionLocal()
    try:
        return db.query(main.Place).count()
    finally:
        db.close()


def test_a_real_place_submission_is_still_accepted():
    assert _submit(55.95, -3.19).status_code == 200
    assert _place_count() == 1


@pytest.mark.parametrize("bad", BAD_LAT, ids=repr)
def test_place_submission_refuses_a_latitude_that_is_not_on_earth(bad):
    _place()                         # the neighbour NaN would slip past
    res = _submit(bad, LON)
    assert res.status_code == 422, res.text
    assert _place_count() == 1


@pytest.mark.parametrize("bad", BAD_LON, ids=repr)
def test_place_submission_refuses_a_longitude_that_is_not_on_earth(bad):
    _place()
    res = _submit(LAT, bad)
    assert res.status_code == 422, res.text
    assert _place_count() == 1


# ── Connect home: every other traveller measures to it ───────────────────────

def _card(**overrides):
    body = {"first_name": "Ann", "last_name": "Lee", "age": 30,
            "gender": "female", "bio": "", "interests": ["hiking"],
            "lat": 55.9486, "lon": -3.1999,
            "location_name": "Edinburgh, United Kingdom"}
    body.update(overrides)
    return _raw("PUT", f"/api/connect/profile/{ANN}", body)


def _profile_count():
    db = main.SessionLocal()
    try:
        return db.query(main.ConnectProfile).count()
    finally:
        db.close()


@pytest.mark.parametrize("bad", BAD_LAT, ids=repr)
def test_connect_home_refuses_a_latitude_that_is_not_on_earth(bad):
    res = _card(lat=bad)
    assert res.status_code == 422, res.text
    assert _profile_count() == 0


@pytest.mark.parametrize("bad", BAD_LON, ids=repr)
def test_connect_home_refuses_a_longitude_that_is_not_on_earth(bad):
    res = _card(lon=bad)
    assert res.status_code == 422, res.text
    assert _profile_count() == 0


# ── The check-in ring (completion_radius_m) ─────────────────────────────────

def _in(*large_area_flags, name="Nowhere in particular"):
    """A stand-in place whose categories carry what the ring reads.

    The flag is what decides, as of 2026-12-08; the name matters only for a
    category the server never decided about (flag None). It used to be the
    name alone, which is how the rule broke -- see test_large_area_ring.py."""
    from types import SimpleNamespace
    return SimpleNamespace(categories=[SimpleNamespace(large_area=f, name=name)
                                       for f in large_area_flags])


def test_the_wide_area_ring_follows_the_flag():
    """Caves joined the wide categories on 2026-12-06 and "Mountain peak" /
    "Lake" on 2026-12-08, both the owner's call. The app's copy of this is
    OfflineVisitQueue.completionRadiusM."""
    assert main.completion_radius_m(_in(True)) == main.LARGE_COMPLETION_RADIUS_M
    assert main.completion_radius_m(_in(False, True)) == 200.0
    assert main.completion_radius_m(_in(False)) == main.BASE_COMPLETION_RADIUS_M
    assert main.completion_radius_m(_in()) == 150.0
    # Never decided: the seed names stand in, so a row the boot seed has not
    # reached keeps the ring it would have had rather than silently narrowing.
    assert main.completion_radius_m(_in(None)) == 150.0
    assert main.completion_radius_m(_in(None, name="Beach")) == 200.0
    # ...and an explicit False still beats the names.
    assert main.completion_radius_m(_in(False, name="Beach")) == 150.0
    for name in ("Cave", "Mountain peak", "Lake"):
        assert name in main._LARGE_AREA_SEED_NAMES
