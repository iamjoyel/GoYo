"""One visibility rule for a spot and everything hung off it.

The photo list returned every photo of a place id whatever the spot's
moderation status, so a spot's photos stayed publicly listable after the spot
was rejected. Check-in, rating and photo upload checked only that the place
existed. The hours and trailheads routes already had the rule; now
_place_visible is the one copy every one of these asks:

  * approved: everyone;
  * pending: only whoever submitted it;
  * rejected, or no such spot: nobody -- a 404, as if it did not exist.

A contributor's own content on a spot that stopped being visible stays theirs
to remove: the photo list still shows the caller their own photos there, and
the replace and delete routes go by ownership alone.

R2 is stubbed and the R2/CDN/Resend variables are blanked before `main` is
imported (backend/.env holds live ones). The maintenance thread is idled.
"""
import io
import os
import sys
import uuid

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_spot_visibility.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _var in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
             "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
             "GOYO_R2_PUBLIC_BASE", "GOYO_CF_ZONE_ID", "GOYO_CF_PURGE_TOKEN",
             "GOYO_RESEND_API_KEY"):
    os.environ[_var] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from PIL import Image  # noqa: E402

client = TestClient(main.app)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


class FakeR2:
    def __init__(self):
        self.puts = []
        self.deleted = []

    def put_object(self, **kw):
        self.puts.append(kw)

    def delete_object(self, Bucket, Key):
        self.deleted.append(Key)


@pytest.fixture(autouse=True)
def r2(monkeypatch):
    fake = FakeR2()
    monkeypatch.setattr(main, "_USE_R2", True)
    monkeypatch.setattr(main, "_r2_client", lambda: fake)
    monkeypatch.setattr(main, "R2_BUCKET", "test-bucket")
    monkeypatch.setattr(main, "R2_PUBLIC_BASE", "https://media.example.test")
    monkeypatch.setattr(main.cdn_purge, "configured", lambda: False)
    monkeypatch.setattr(main, "run_scheduled_maintenance", lambda force=False: {})
    monkeypatch.setattr(main, "run_media_deletion_sweep", lambda: {})
    main._RATE_STORES.pop("visit_photo", None)
    main._TOKEN_VERSIONS.clear()
    main.AccessGuardMiddleware._auth_hits.clear()
    return fake


# ── fixtures ─────────────────────────────────────────────────────────────────

LAT, LON = -33.8568, 151.2153


def _addr(tag):
    return f"{tag}-{uuid.uuid4().hex[:8]}@spots.test"


def _account(email, role="User"):
    db = main.SessionLocal()
    try:
        u = main.User(user_name="u" + uuid.uuid4().hex[:12], email=email,
                      password="x", role=role, status="Active",
                      joined="2026-01-01")
        db.add(u)
        db.commit()
        # An admin's session is a mailed-code one (admin routes demand it).
        token = main.create_session_token(
            email, 0, uid=u.id, es=u.email_since,
            **({"amr": "otp"} if role == "Admin" else {}))
        return {"email": email, "id": u.id,
                "headers": {"Authorization": f"Bearer {token}"}}
    finally:
        db.close()


def _spot(status, created_by=None):
    db = main.SessionLocal()
    try:
        # A spot of its own per test: places are unique on lat/lon.
        p = main.Place(place_name="Spot " + uuid.uuid4().hex[:6],
                       latitude=LAT + uuid.uuid4().int % 10**6 / 10**9,
                       longitude=LON, description="x", rating=0,
                       num_ratings=0, status=status, created_by=created_by,
                       created_at="2026-01-01")
        db.add(p)
        db.commit()
        return p.id
    finally:
        db.close()


def _visited(account, place_id):
    db = main.SessionLocal()
    try:
        db.add(main.PlaceVisit(user_email=account["email"], place_id=place_id,
                               visited_at="2026-01-02", user_id=account["id"],
                               owner_state="owned"))
        db.commit()
    finally:
        db.close()


def _jpeg(colour=(10, 120, 200)):
    buf = io.BytesIO()
    Image.new("RGB", (900, 600), colour).save(buf, "JPEG")
    return buf.getvalue()


def _upload(account, place_id, colour=(10, 120, 200)):
    return client.post(f"/api/app/places/{place_id}/photos",
                       data={"user_email": account["email"]},
                       files={"file": ("a.jpg", _jpeg(colour), "image/jpeg")},
                       headers=account["headers"])


def _list(place_id, account=None):
    return client.get(f"/api/app/places/{place_id}/photos",
                      headers=account["headers"] if account else {})


def _check_in(account, place_id):
    db = main.SessionLocal()
    try:
        p = db.get(main.Place, place_id)
        lat, lon = p.latitude, p.longitude
    finally:
        db.close()
    return client.post(f"/api/app/places/{place_id}/visit",
                       json={"user_email": account["email"], "lat": lat,
                             "lon": lon, "accuracy_m": 5},
                       headers=account["headers"])


def _rate(account, place_id, rating=4):
    return client.post(f"/api/app/places/{place_id}/rate",
                       params={"rating": rating,
                               "user_email": account["email"]},
                       headers=account["headers"])


def _reject(place_id):
    admin = _account(_addr("admin"), role="Admin")
    r = client.put(f"/api/admin/places/{place_id}/status",
                   json={"status": "rejected",
                         "rejection_reason": "Not a real place"},
                   headers=admin["headers"])
    assert r.status_code == 200, r.text


def _photo_rows(place_id):
    db = main.SessionLocal()
    try:
        return {p.id: p.user_id for p in db.query(main.VisitPhoto).filter(
            main.VisitPhoto.place_id == place_id)}
    finally:
        db.close()


# ── An approved spot with photos, then rejected ──────────────────────────────

@pytest.fixture()
def rejected():
    """An approved spot two travellers checked in at and photographed, then
    rejected by moderation the real way."""
    ann, ben, cat = (_account(_addr(t)) for t in ("ann", "ben", "cat"))
    place = _spot("approved")
    for who in (ann, ben):
        _visited(who, place)
    assert _upload(ann, place, (1, 2, 3)).status_code == 200
    assert _upload(ann, place, (4, 5, 6)).status_code == 200
    assert _upload(ben, place, (7, 8, 9)).status_code == 200
    assert len(_list(place).json()) == 3           # public while approved
    _reject(place)
    return {"place": place, "ann": ann, "ben": ben, "cat": cat}


def test_a_rejected_spots_photos_are_no_longer_publicly_listed(rejected):
    place = rejected["place"]
    assert _list(place).status_code == 404                     # signed out
    assert _list(place, rejected["cat"]).status_code == 404    # none of hers


def test_each_contributor_still_sees_only_their_own_photos_there(rejected):
    place, ann, ben = rejected["place"], rejected["ann"], rejected["ben"]
    mine = _list(place, ann)
    assert mine.status_code == 200
    assert len(mine.json()) == 2 and all(p["mine"] for p in mine.json())
    assert {p["id"] for p in mine.json()} == {
        pid for pid, uid in _photo_rows(place).items() if uid == ann["id"]}
    theirs = _list(place, ben).json()
    assert len(theirs) == 1 and theirs[0]["mine"]


def test_a_contributor_can_still_remove_and_replace_their_own(rejected, r2):
    place, ann = rejected["place"], rejected["ann"]
    first, second = (p["id"] for p in _list(place, ann).json())
    r = client.delete(f"/api/app/places/{place}/photos/{first}",
                      headers=ann["headers"])
    assert r.status_code == 200, r.text
    r = client.put(f"/api/app/places/{place}/photos/{second}",
                   files={"file": ("b.jpg", _jpeg((90, 90, 90)), "image/jpeg")},
                   headers=ann["headers"])
    assert r.status_code == 200, r.text
    assert [p["id"] for p in _list(place, ann).json()] == [second]
    # Someone else's photo is still not theirs to touch.
    bens = next(pid for pid, uid in _photo_rows(place).items()
                if uid == rejected["ben"]["id"])
    r = client.delete(f"/api/app/places/{place}/photos/{bens}",
                      headers=ann["headers"])
    assert r.status_code == 404


def test_no_new_photo_check_in_or_rating_on_a_rejected_spot(rejected, r2):
    place, ann, cat = rejected["place"], rejected["ann"], rejected["cat"]
    stored = len(r2.puts)
    r = _upload(rejected["ben"], place, (20, 20, 20))
    assert r.status_code == 404, r.text
    assert len(r2.puts) == stored                   # refused before storing
    assert _check_in(cat, place).status_code == 404
    assert _rate(ann, place).status_code == 404     # visited, still refused
    assert len(_photo_rows(place)) == 3


def test_the_hours_route_answers_the_same(rejected):
    place = rejected["place"]
    assert client.get(f"/api/app/places/{place}/hours").status_code == 404
    assert client.get(f"/api/app/places/{place}/hours",
                      headers=rejected["ann"]["headers"]).status_code == 404


# ── Pending: its submitter only ──────────────────────────────────────────────

def test_a_pending_spot_is_open_to_its_submitter_and_nobody_else(r2):
    sue, tom = _account(_addr("sue")), _account(_addr("tom"))
    place = _spot("pending", created_by=sue["email"])

    r = _check_in(sue, place)
    assert r.status_code == 200, r.text
    assert _upload(sue, place).status_code == 200
    assert _rate(sue, place).status_code == 200
    assert len(_list(place, sue).json()) == 1

    assert _list(place).status_code == 404
    assert _list(place, tom).status_code == 404
    assert _check_in(tom, place).status_code == 404
    _visited(tom, place)                # however it got there
    assert _upload(tom, place).status_code == 404
    assert _rate(tom, place).status_code == 404


def test_a_rejection_during_an_upload_drops_the_stored_file(r2, monkeypatch):
    ann = _account(_addr("mid"))
    place = _spot("approved")
    _visited(ann, place)
    real_save = main._store_upload      # what the route stores through

    def save_then_reject(*args, **kwargs):
        stored = real_save(*args, **kwargs)
        db = main.SessionLocal()
        try:
            db.get(main.Place, place).status = "rejected"
            db.commit()
        finally:
            db.close()
        return stored

    monkeypatch.setattr(main, "_store_upload", save_then_reject)
    r = _upload(ann, place)
    assert r.status_code == 404, r.text
    assert _photo_rows(place) == {}
    db = main.SessionLocal()
    try:
        # The file stored for the refused photo is queued to go, not left.
        assert db.query(main.MediaDeletionJob).filter(
            main.MediaDeletionJob.reason == "visit_photo_unsaved").count() >= 1
    finally:
        db.close()


# ── Approved and missing spots: as before ────────────────────────────────────

def test_an_approved_spot_is_unchanged(r2):
    ann, bo = _account(_addr("ann")), _account(_addr("bo"))
    place = _spot("approved")
    assert _list(place).json() == []
    assert _check_in(ann, place).status_code == 200
    assert _upload(ann, place).status_code == 200
    assert _rate(ann, place).status_code == 200
    listed = _list(place).json()
    assert len(listed) == 1 and listed[0]["user_email"] is None
    assert _list(place, bo).json()[0]["mine"] is False


def test_a_spot_that_does_not_exist_lists_nothing():
    ann = _account(_addr("ghost"))
    assert _list(987654321).status_code == 404
    assert _list(987654321, ann).status_code == 404
