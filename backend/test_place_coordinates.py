"""How precisely a place's coordinates are stored, and what still counts as a
duplicate once they are precise.

Coordinates used to be rounded to 4 decimal places on every write -- about
11 m, enough to move a doorway into the middle of the road. The columns are
`Float` (Postgres `double precision`, ~15 significant digits), so that was
never a storage limit: it was a `round(..., 4)` on the way in, and these tests
pin the 7 dp (~1.1 cm) that replaced it.

The second half matters more than it looks. That rounding was also the only
reason the admin duplicate check ever matched anything: it collapsed every
coordinate in an ~11 m cell onto one value, and the check compared for exact
equality. Keeping the precision without replacing that tolerance would have
quietly retired the "Location already exists" guard, so the window is pinned
here too -- one test that it still catches a near-duplicate, one that it does
not swallow a genuinely different spot.

Same database hazard as the other API test modules: a full-suite run must set
GOYO_DATABASE_URL in the shell before pytest starts.
"""
import os
import sys

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_place_coordinates.db")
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

client = TestClient(main.app)

_ADMIN_EMAIL = "coord_admin@test.com"

# Somewhere far from the other modules' fixtures, which cluster around 52.5.
LAT = 55.9444321
LON = -3.1883749

# 1 degree of latitude is ~111,320 m here, so these are ~4.5 m and ~50 m.
NEARLY_THE_SAME = 0.00004
PLAINLY_ELSEWHERE = 0.00045


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _headers():
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(main.User.email == _ADMIN_EMAIL).first():
            db.add(main.User(user_name="coord_admin", email=_ADMIN_EMAIL,
                             role="Admin", status="Active"))
            db.commit()
    finally:
        db.close()
    return {"Authorization":
            f"Bearer {main.create_session_token(_ADMIN_EMAIL, amr='otp')}"}


def _create(name, lat, lon):
    return client.post("/api/admin/places", headers=_headers(), json={
        "place_name": name, "latitude": lat, "longitude": lon,
        "description": "", "image_url": "", "is_paid": False,
        "is_24_hours": False, "category_ids": [],
    })


def _stored(place_id):
    db = main.SessionLocal()
    try:
        row = db.query(main.Place).filter(main.Place.id == place_id).first()
        return row.latitude, row.longitude
    finally:
        db.close()


# ── Precision ────────────────────────────────────────────────────────────────

def test_the_precision_is_seven_decimal_places():
    assert main.COORD_DP == 7


def test_a_created_place_keeps_all_seven_decimals():
    res = _create("Coord precise", LAT, LON)
    assert res.status_code == 200, res.text
    body = res.json()

    assert body["latitude"] == LAT
    assert body["longitude"] == LON
    # And in the database, not just in the response it echoed back.
    assert _stored(body["id"]) == (LAT, LON)


def test_an_edit_keeps_all_seven_decimals():
    created = _create("Coord edited", LAT + 0.01, LON + 0.01)
    assert created.status_code == 200, created.text
    place_id = created.json()["id"]

    moved_lat, moved_lon = LAT + 0.0123456, LON + 0.0123456
    res = client.put(f"/api/admin/places/{place_id}", headers=_headers(), json={
        "place_name": "Coord edited", "latitude": moved_lat,
        "longitude": moved_lon, "category_ids": [],
    })
    assert res.status_code == 200, res.text
    assert _stored(place_id) == (round(moved_lat, 7), round(moved_lon, 7))


def test_the_old_four_decimal_rounding_is_gone():
    # The regression this file exists for: at 4 dp both of these collapsed
    # onto 55.9444 and the second was refused as a duplicate of the first.
    res = _create("Coord not truncated", 55.1234567, -3.7654321)
    assert res.status_code == 200, res.text
    lat, lon = _stored(res.json()["id"])
    assert lat == 55.1234567, f"stored {lat}, so something still rounds"
    assert lon == -3.7654321, f"stored {lon}, so something still rounds"


# ── The duplicate guard that the rounding used to provide ────────────────────

def test_a_spot_a_few_metres_away_is_still_a_duplicate():
    first = _create("Coord dup base", 56.1000000, -4.1000000)
    assert first.status_code == 200, first.text

    again = _create("Coord dup retry", 56.1000000 + NEARLY_THE_SAME, -4.1000000)

    assert again.status_code == 400, again.text
    assert again.json()["detail"] == "Location already exists"


def test_a_spot_fifty_metres_away_is_a_different_place():
    # The window has to be a window. If this fails, the guard has quietly
    # become an exact-match check that catches nothing.
    base = _create("Coord far base", 56.2000000, -4.2000000)
    assert base.status_code == 200, base.text

    other = _create("Coord far other", 56.2000000 + PLAINLY_ELSEWHERE, -4.2000000)

    assert other.status_code == 200, other.text
    assert other.json()["id"] != base.json()["id"]


def test_the_duplicate_window_looks_at_longitude_too():
    base = _create("Coord lon base", 56.3000000, -4.3000000)
    assert base.status_code == 200, base.text

    # Same latitude, far enough east: a different place, not a duplicate.
    east = _create("Coord lon east", 56.3000000, -4.3000000 + PLAINLY_ELSEWHERE)
    assert east.status_code == 200, east.text

    # Same latitude, a few metres east: the same place being added twice.
    nudged = _create("Coord lon nudged", 56.3000000, -4.3000000 + NEARLY_THE_SAME)
    assert nudged.status_code == 400, nudged.text
