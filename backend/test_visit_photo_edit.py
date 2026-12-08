"""A traveller's own visit photos can be replaced and deleted, three at most.

Owner request, 2026-11-22: "users can edit or reupload or delete photos they add
after completing a spot ... upto 3 photos". Each spot keeps at most three visit
photos per account. Replace swaps the file of one photo in place (same row, so
it keeps its place on the wall); delete removes it. Only the account that added
the photo may do either -- ownership is users.id, never the address -- and
anyone else is told the photo does not exist. The file let go of is queued in
media_deletion_jobs in the same commit (original and both thumbnails), unless
another row still shows it.

R2 is stubbed and the R2/CDN/Resend variables are blanked before `main` is
imported, because backend/.env holds live ones and load_dotenv() would read
them. The maintenance thread main starts at import is idled.
"""
import io
import json
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_visit_photo_edit.db")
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


# ── stubs ────────────────────────────────────────────────────────────────────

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
    return fake


@pytest.fixture(autouse=True)
def _no_background_sweeps(monkeypatch):
    monkeypatch.setattr(main, "run_scheduled_maintenance", lambda force=False: {})
    monkeypatch.setattr(main, "run_media_deletion_sweep", lambda: {})


@pytest.fixture(autouse=True)
def _clean_db():
    main._RATE_STORES.pop("visit_photo", None)
    db = main.SessionLocal()
    for model in (main.MediaDeletionJob, main.VisitPhoto, main.PlaceVisit,
                  main.Place, main.User):
        db.query(model).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()
    yield


# ── fixtures ─────────────────────────────────────────────────────────────────

OWNER = "owner@x.com"
OTHER = "other@x.com"


def _user(db, email):
    u = main.User(user_name=email.split("@")[0], email=email, password="x",
                  role="User", status="Active", joined="2026-01-01")
    db.add(u)
    db.flush()
    return u


def _setup():
    """Two accounts, one approved spot, and the owner's check-in there."""
    db = main.SessionLocal()
    owner, other = _user(db, OWNER), _user(db, OTHER)
    place = main.Place(place_name="Spot", latitude=1.0, longitude=1.0,
                       description="x", rating=0, num_ratings=0,
                       status="approved", created_at="2026-01-01")
    db.add(place)
    db.flush()
    for u in (owner, other):
        db.add(main.PlaceVisit(user_email=u.email, place_id=place.id,
                               visited_at="2026-01-02", user_id=u.id,
                               owner_state="owned"))
    db.commit()
    ids = {"owner": owner.id, "other": other.id, "place": place.id,
           "owner_es": owner.email_since, "other_es": other.email_since}
    db.close()
    return ids


def _auth(email, uid, es):
    token = main.create_session_token(email, 0, uid=uid, es=es)
    return {"Authorization": f"Bearer {token}"}


def _owner(ids):
    return _auth(OWNER, ids["owner"], ids["owner_es"])


def _other(ids):
    return _auth(OTHER, ids["other"], ids["other_es"])


def _jpeg(colour=(10, 120, 200)):
    buf = io.BytesIO()
    Image.new("RGB", (900, 600), colour).save(buf, "JPEG")
    return buf.getvalue()


def _file(colour=(10, 120, 200)):
    return {"file": ("a.jpg", _jpeg(colour), "image/jpeg")}


def _add(ids, colour=(10, 120, 200)):
    return client.post(f"/api/app/places/{ids['place']}/photos",
                       data={"user_email": OWNER}, files=_file(colour),
                       headers=_owner(ids))


def _photos(place_id, headers=None):
    r = client.get(f"/api/app/places/{place_id}/photos", headers=headers or {})
    assert r.status_code == 200, r.text
    return r.json()


def _row(photo_id):
    db = main.SessionLocal()
    try:
        row = db.query(main.VisitPhoto).filter(main.VisitPhoto.id == photo_id).first()
        return None if row is None else (row.image_url, row.user_id)
    finally:
        db.close()


def _queued_keys():
    db = main.SessionLocal()
    try:
        keys = set()
        for job in db.query(main.MediaDeletionJob).all():
            keys |= set(json.loads(job.all_keys))
        return keys
    finally:
        db.close()


def _three(ids):
    for colour in ((1, 2, 3), (40, 50, 60), (70, 80, 90)):
        assert _add(ids, colour).status_code == 200
    return _photos(ids["place"], _owner(ids))


# ── the limit ────────────────────────────────────────────────────────────────

def test_the_fourth_photo_is_refused_before_anything_is_stored(r2):
    ids = _setup()
    _three(ids)
    stored = len(r2.puts)
    r = _add(ids, (200, 10, 10))
    assert r.status_code == 400
    assert "3 photos" in r.json()["detail"]
    assert "Replace or delete" in r.json()["detail"]
    assert len(_photos(ids["place"])) == 3
    assert len(r2.puts) == stored, "a refused photo must not be uploaded"


def test_the_limit_is_checked_again_after_the_upload(monkeypatch):
    """Two uploads at once with two photos held both passed the count before
    either wrote its row, and the spot ended up with four. The count is
    repeated under a lock after the upload; the loser's file is queued."""
    ids = _setup()
    for colour in ((1, 2, 3), (40, 50, 60)):
        assert _add(ids, colour).status_code == 200
    # The routes store through _store_upload (save_upload_image plus the
    # photo safety gate), so that is where the other request cuts in.
    real = main._store_upload

    def racing_upload(file, personal=False, gate=None):
        url, passed = real(file, personal=personal, gate=gate)
        side = main.SessionLocal()       # the other request commits meanwhile
        side.add(main.VisitPhoto(user_email=OWNER, place_id=ids["place"],
                                 image_url="/uploads/racer.jpg",
                                 created_at="2026-01-03", user_id=ids["owner"],
                                 owner_state="owned"))
        side.commit()
        side.close()
        racing_upload.url = url
        return url, passed

    monkeypatch.setattr(main, "_store_upload", racing_upload)
    r = _add(ids, (200, 10, 10))
    assert r.status_code == 400, r.text
    assert len(_photos(ids["place"])) == 3
    assert set(main.media_object_keys(racing_upload.url)) <= _queued_keys()


def test_a_deleted_photo_frees_its_slot():
    ids = _setup()
    photos = _three(ids)
    r = client.delete(f"/api/app/places/{ids['place']}/photos/{photos[0]['id']}",
                      headers=_owner(ids))
    assert r.status_code == 200, r.text
    assert _add(ids, (5, 5, 5)).status_code == 200


# ── replace ──────────────────────────────────────────────────────────────────

def test_the_owner_replaces_a_photo_in_place_and_its_old_keys_are_queued(r2):
    ids = _setup()
    before = _three(ids)
    target = before[1]                       # the middle one
    r = client.put(f"/api/app/places/{ids['place']}/photos/{target['id']}",
                   files=_file((250, 250, 0)), headers=_owner(ids))
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["id"] == target["id"]
    assert body["image_url"] != target["image_url"]

    after = _photos(ids["place"], _owner(ids))
    assert [p["id"] for p in after] == [p["id"] for p in before], "order kept"
    assert after[1]["image_url"] == body["image_url"]
    assert set(main.media_object_keys(target["image_url"])) <= _queued_keys()
    # Nothing else was let go of.
    for p in (before[0], before[2]):
        assert not set(main.media_object_keys(p["image_url"])) & _queued_keys()
    # The new file went through the personal-photo pipeline.
    assert r2.puts[-1]["CacheControl"] == main.PERSONAL_MEDIA_CACHE_CONTROL


def test_a_replace_that_fails_validation_keeps_the_old_photo():
    ids = _setup()
    photo = _three(ids)[0]
    r = client.put(f"/api/app/places/{ids['place']}/photos/{photo['id']}",
                   files={"file": ("a.jpg", b"not an image at all", "image/jpeg")},
                   headers=_owner(ids))
    assert r.status_code == 400
    assert _row(photo["id"])[0] == photo["image_url"]
    assert _queued_keys() == set()


def test_a_replace_is_stripped_of_metadata():
    """The replace goes through save_upload_image like an add (audit #20)."""
    ids = _setup()
    photo = _three(ids)[0]
    exif = Image.Exif()
    exif[0x010F] = "SecretCam"               # Make
    buf = io.BytesIO()
    Image.new("RGB", (800, 600), (9, 9, 9)).save(buf, "JPEG", exif=exif.tobytes())
    stored = {}
    real_put = main._put_object

    def capture(name, data, mime, cache):
        stored.setdefault("first", data)
        return real_put(name, data, mime, cache)

    main._put_object, saved = capture, main._put_object
    try:
        r = client.put(f"/api/app/places/{ids['place']}/photos/{photo['id']}",
                       files={"file": ("a.jpg", buf.getvalue(), "image/jpeg")},
                       headers=_owner(ids))
    finally:
        main._put_object = saved
    assert r.status_code == 200, r.text
    assert b"SecretCam" not in stored["first"]


def test_a_photo_deleted_during_the_upload_queues_the_new_file(monkeypatch):
    ids = _setup()
    photo = _three(ids)[0]
    real = main._store_upload

    def deleting_upload(file, personal=False, gate=None):
        url, passed = real(file, personal=personal, gate=gate)
        side = main.SessionLocal()
        side.query(main.VisitPhoto).filter(main.VisitPhoto.id == photo["id"]).delete()
        side.commit()
        side.close()
        deleting_upload.url = url
        return url, passed

    monkeypatch.setattr(main, "_store_upload", deleting_upload)
    r = client.put(f"/api/app/places/{ids['place']}/photos/{photo['id']}",
                   files=_file((1, 1, 1)), headers=_owner(ids))
    assert r.status_code == 404
    assert set(main.media_object_keys(deleting_upload.url)) <= _queued_keys()


# ── who may ──────────────────────────────────────────────────────────────────

def test_another_account_cannot_replace_or_delete_it(r2):
    ids = _setup()
    photo = _three(ids)[0]
    stored = len(r2.puts)
    url = f"/api/app/places/{ids['place']}/photos/{photo['id']}"
    r = client.put(url, files=_file((3, 3, 3)), headers=_other(ids))
    assert r.status_code == 404
    r = client.delete(url, headers=_other(ids))
    assert r.status_code == 404
    assert _row(photo["id"]) == (photo["image_url"], ids["owner"])
    assert _queued_keys() == set()
    assert len(r2.puts) == stored, "nothing is uploaded for a refused replace"


def test_without_a_session_it_is_401():
    ids = _setup()
    photo = _three(ids)[0]
    url = f"/api/app/places/{ids['place']}/photos/{photo['id']}"
    assert client.put(url, files=_file()).status_code == 401
    assert client.delete(url).status_code == 401
    assert _row(photo["id"])[0] == photo["image_url"]


def test_a_photo_is_addressed_by_its_own_spot():
    ids = _setup()
    photo = _three(ids)[0]
    db = main.SessionLocal()
    elsewhere = main.Place(place_name="Elsewhere", latitude=2.0, longitude=2.0,
                           description="x", rating=0, num_ratings=0,
                           status="approved", created_at="2026-01-01")
    db.add(elsewhere)
    db.commit()
    other_place = elsewhere.id
    db.close()
    r = client.delete(f"/api/app/places/{other_place}/photos/{photo['id']}",
                      headers=_owner(ids))
    assert r.status_code == 404
    assert _row(photo["id"]) is not None


def test_a_legacy_row_with_no_account_is_nobodys_to_edit():
    ids = _setup()
    db = main.SessionLocal()
    legacy = main.VisitPhoto(user_email=OWNER, place_id=ids["place"],
                             image_url="/uploads/legacy.jpg",
                             created_at="2025-01-01")    # user_id NULL
    db.add(legacy)
    db.commit()
    legacy_id = legacy.id
    db.close()
    r = client.delete(f"/api/app/places/{ids['place']}/photos/{legacy_id}",
                      headers=_owner(ids))
    assert r.status_code == 404
    assert _row(legacy_id) is not None


# ── delete ───────────────────────────────────────────────────────────────────

def test_the_owner_deletes_a_photo_and_its_keys_are_queued():
    ids = _setup()
    photo = _three(ids)[2]
    r = client.delete(f"/api/app/places/{ids['place']}/photos/{photo['id']}",
                      headers=_owner(ids))
    assert r.status_code == 200, r.text
    assert r.json() == {"status": "deleted", "id": photo["id"]}
    assert _row(photo["id"]) is None
    assert set(main.media_object_keys(photo["image_url"])) <= _queued_keys()
    assert len(_photos(ids["place"])) == 2


def test_a_file_another_row_still_shows_is_kept():
    """Shape #16: a visit photo promoted to the spot's own picture is one file
    with two owners, and deleting the visit photo must not take the spot's."""
    ids = _setup()
    photo = _three(ids)[0]
    db = main.SessionLocal()
    place = db.query(main.Place).filter(main.Place.id == ids["place"]).first()
    place.image_url = photo["image_url"]
    db.commit()
    db.close()
    r = client.delete(f"/api/app/places/{ids['place']}/photos/{photo['id']}",
                      headers=_owner(ids))
    assert r.status_code == 200
    assert _queued_keys() == set()


# ── what GET says ────────────────────────────────────────────────────────────

def test_get_marks_only_the_callers_own_photos():
    ids = _setup()
    _three(ids)
    mine = _photos(ids["place"], _owner(ids))
    assert all(p["mine"] is True and p["user_email"] == OWNER for p in mine)
    theirs = _photos(ids["place"], _other(ids))
    assert all(p["mine"] is False and p["user_email"] is None for p in theirs)
    anon = _photos(ids["place"])
    assert all(p["mine"] is False and p["user_email"] is None for p in anon)


# ── rate limit ───────────────────────────────────────────────────────────────

def test_adds_and_replaces_share_a_rate_limit(monkeypatch):
    ids = _setup()
    monkeypatch.setattr(main, "_VISIT_PHOTO_ACCOUNT_LIMIT", 2)
    assert _add(ids, (1, 2, 3)).status_code == 200
    photo = _photos(ids["place"], _owner(ids))[0]
    url = f"/api/app/places/{ids['place']}/photos/{photo['id']}"
    assert client.put(url, files=_file((4, 4, 4)),
                      headers=_owner(ids)).status_code == 200
    assert client.put(url, files=_file((5, 5, 5)),
                      headers=_owner(ids)).status_code == 429
    assert _add(ids, (6, 6, 6)).status_code == 429
    # Deleting is never rationed.
    assert client.delete(url, headers=_owner(ids)).status_code == 200
