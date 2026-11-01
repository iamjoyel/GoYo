"""A traveller's place submission cannot set what only an admin may set.

Security audit 2026-10-31, finding 12. POST /api/app/places built the row from the whole
request body, so a submission could carry `seed_rating` and `seed_count` (the admin's
baseline, blended into the public rating once the place is approved: 5 stars from a
million "people" that real ratings cannot move) and any external `image_url` (a tracking
beacon for everyone who opens the spot, the admin reviewing it included). And the spacing
error named other people's PENDING places and how far away they were, so probing
coordinates mapped submissions nobody had approved yet.

Now the row is built from the fields a traveller really supplies; the seed baseline is
zero; the image is kept only if it is one of our own /uploads/ files; and a pending
neighbour is not named. `is_paid` stays: the app's own submit sheet has a Paid toggle.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_place_submit_fields.db")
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

ANN = "ann@example.com"
BEN = "ben@example.com"
LAT, LON = 55.9500, -3.1900


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _wipe():
    db = main.SessionLocal()
    for model in (main.Place, main.User):
        db.query(model).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    db = main.SessionLocal()
    for email in (ANN, BEN):
        db.add(main.User(user_name=email.split("@")[0], email=email, password="x",
                         role="User", status="Active", joined="2026-01-01"))
    db.commit()
    db.close()
    yield
    _wipe()          # the CI run shares one database across files: leave no rows behind


def _submit(email, name="Quiet Bench", lat=LAT, lon=LON, **extra):
    body = {"place_name": name, "latitude": lat, "longitude": lon,
            "description": "A bench.", "created_by": email, **extra}
    token = main.create_session_token(email)
    return client.post("/api/app/places", json=body,
                       headers={"Authorization": f"Bearer {token}"})


def _stored(name):
    db = main.SessionLocal()
    try:
        return db.query(main.Place).filter(main.Place.place_name == name).one()
    finally:
        db.close()


def _approved_place(name, lat=LAT, lon=LON):
    db = main.SessionLocal()
    db.add(main.Place(place_name=name, latitude=lat, longitude=lon, description="x",
                      rating=0, num_ratings=0, status="approved",
                      created_at="2026-01-01", created_by="admin@goyo.com"))
    db.commit()
    db.close()


# -- the admin's rating baseline -------------------------------------------------

def test_a_submission_cannot_carry_a_seed_rating():
    r = _submit(ANN, seed_rating=5.0, seed_count=1_000_000)
    assert r.status_code == 200, r.text
    place = _stored("Quiet Bench")
    assert (place.seed_rating or 0.0) == 0.0
    assert (place.seed_count or 0) == 0


def test_the_response_does_not_echo_a_seed_either():
    r = _submit(ANN, seed_rating=4.5, seed_count=50)
    assert r.json()["seed_rating"] == 0.0 and r.json()["seed_count"] == 0


def test_rating_and_review_count_still_cannot_be_set():
    r = _submit(ANN, rating=5.0, num_ratings=99)
    assert r.status_code == 200, r.text
    place = _stored("Quiet Bench")
    assert (place.rating or 0.0) == 0.0 and (place.num_ratings or 0) == 0


def test_a_submission_is_always_pending_whatever_it_claims():
    r = _submit(ANN, status="approved")
    assert r.status_code == 200, r.text
    assert _stored("Quiet Bench").status == "pending"


# -- the image -------------------------------------------------------------------

@pytest.mark.parametrize("url", [
    "https://tracker.example/pixel.png",
    "http://tracker.example/pixel.png",
    "//tracker.example/pixel.png",
    "javascript:alert(1)",
    "data:image/png;base64,AAAA",
    "/uploads/../secret.png",
    "/uploads/a.png?x=https://tracker.example",
    "/uploads/a.png#frag",
    "/other/a.png",
    "uploads/a.png",
    "",
])
def test_an_image_that_is_not_one_of_our_uploads_is_dropped(url):
    r = _submit(ANN, image_url=url)
    assert r.status_code == 200, r.text
    assert _stored("Quiet Bench").image_url in (None, "")


def test_one_of_our_own_upload_paths_is_kept():
    r = _submit(ANN, image_url="/uploads/3f2b9c1e-0d7a-4a55-9e0c-1a2b3c4d5e6f.jpg")
    assert r.status_code == 200, r.text
    assert _stored("Quiet Bench").image_url == \
        "/uploads/3f2b9c1e-0d7a-4a55-9e0c-1a2b3c4d5e6f.jpg"


# -- what a traveller really supplies is untouched --------------------------------

def test_the_fields_a_traveller_supplies_are_all_stored():
    r = _submit(ANN, is_paid=True, is_24_hours=False, opening_time="09:00",
                closing_time="17:30")
    assert r.status_code == 200, r.text
    place = _stored("Quiet Bench")
    assert place.is_paid is True
    assert (place.opening_time, place.closing_time) == ("09:00", "17:30")
    assert place.description == "A bench."
    assert place.created_by == ANN
    assert (place.latitude, place.longitude) == (LAT, LON)


def test_open_all_day_clears_the_two_times():
    r = _submit(ANN, is_24_hours=True, opening_time="09:00", closing_time="17:30")
    assert r.status_code == 200, r.text
    place = _stored("Quiet Bench")
    assert place.is_24_hours is True
    assert place.opening_time is None and place.closing_time is None


# -- the spacing rule says no without naming anyone's pending place ----------------

def test_a_pending_neighbour_is_not_named_or_measured():
    assert _submit(ANN, name="Secret Pending Cafe").status_code == 200
    r = _submit(BEN, name="Ben's Spot")
    assert r.status_code == 400, r.text
    detail = r.json()["detail"]
    assert "Secret Pending Cafe" not in detail
    assert " m away" not in detail
    assert str(main.MIN_PLACE_SPACING_M) in detail, "it should still say why"


def test_an_approved_neighbour_is_still_named_because_that_is_public():
    _approved_place("Public Castle")
    r = _submit(BEN, name="Ben's Spot")
    assert r.status_code == 400, r.text
    assert "Public Castle" in r.json()["detail"]


def test_a_place_far_enough_away_is_accepted():
    assert _submit(ANN, name="Near Cafe").status_code == 200
    far = _submit(BEN, name="Far Cafe", lat=LAT + 0.05)        # about 5.5 km
    assert far.status_code == 200, far.text
