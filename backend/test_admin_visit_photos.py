"""Admins can list a spot's traveller (visit) photos and delete one of them.

Owner request, 2026-11-27: admins need to remove one traveller's photo
without deleting the whole spot, and the admin panel never showed these
photos at all. GET /api/admin/places/{id}/photos lists every visit photo on
the spot -- pending and rejected spots too, since admins moderate everything
-- with the account id but never the traveller's address. DELETE
/api/admin/places/{id}/photos/{pid} goes through the same path as the owner's
own delete (_delete_visit_photo): the row goes, and its file (original and
both thumbnails) is queued in media_deletion_jobs in the same commit. The
audit row names the spot and the photo id, never the traveller's address.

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
                           "_test_admin_visit_photos.db")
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
    (db.query(main.AuditLog)
     .filter(main.AuditLog.action == "visit_photo_delete").delete())
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()
    yield


# ── fixtures ─────────────────────────────────────────────────────────────────

OWNER = "photo_owner@x.com"
OTHER = "photo_other@x.com"
ADMIN = "photo_admin@x.com"


def _user(db, email, role="User"):
    u = main.User(user_name=email.split("@")[0], email=email, password="x",
                  role=role, status="Active", joined="2026-01-01")
    db.add(u)
    db.flush()
    return u


_coords = iter(range(1, 10_000))


def _place(db, status="approved", name="Lighthouse Point"):
    n = next(_coords)
    place = main.Place(place_name=name, latitude=10.0 + n * 0.01,
                       longitude=20.0 + n * 0.01, description="x", rating=0,
                       num_ratings=0, status=status, created_at="2026-01-01")
    db.add(place)
    db.flush()
    return place


def _setup(status="approved"):
    """Two travellers who completed one spot, a second spot, and an admin."""
    db = main.SessionLocal()
    owner, other = _user(db, OWNER), _user(db, OTHER)
    _user(db, ADMIN, role="Admin")
    place = _place(db, status=status)
    elsewhere = _place(db, name="Elsewhere")
    for u in (owner, other):
        for p in (place, elsewhere):
            db.add(main.PlaceVisit(user_email=u.email, place_id=p.id,
                                   visited_at="2026-01-02", user_id=u.id,
                                   owner_state="owned"))
    db.commit()
    ids = {"owner": owner.id, "other": other.id, "place": place.id,
           "elsewhere": elsewhere.id,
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


def _admin():
    return {"Authorization":
            f"Bearer {main.create_session_token(ADMIN, amr='otp')}"}


def _jpeg(colour):
    buf = io.BytesIO()
    Image.new("RGB", (900, 600), colour).save(buf, "JPEG")
    return buf.getvalue()


def _add(ids, headers, email, place=None, colour=(10, 120, 200)):
    r = client.post(f"/api/app/places/{place or ids['place']}/photos",
                    data={"user_email": email},
                    files={"file": ("a.jpg", _jpeg(colour), "image/jpeg")},
                    headers=headers)
    assert r.status_code == 200, r.text
    return r.json()


def _row(photo_id):
    db = main.SessionLocal()
    try:
        row = db.query(main.VisitPhoto).filter(main.VisitPhoto.id == photo_id).first()
        return None if row is None else (row.image_url, row.user_id)
    finally:
        db.close()


def _jobs():
    db = main.SessionLocal()
    try:
        return [(j.reason, set(json.loads(j.all_keys)))
                for j in db.query(main.MediaDeletionJob).all()]
    finally:
        db.close()


def _audits():
    db = main.SessionLocal()
    try:
        return [(a.actor, a.target, a.detail, a.severity)
                for a in db.query(main.AuditLog)
                .filter(main.AuditLog.action == "visit_photo_delete").all()]
    finally:
        db.close()


def _admin_delete(place_id, photo_id, headers=None):
    return client.delete(f"/api/admin/places/{place_id}/photos/{photo_id}",
                         headers=_admin() if headers is None else headers)


# ── delete ───────────────────────────────────────────────────────────────────

def test_an_admin_deletes_one_photo_and_its_files_are_queued(r2):
    ids = _setup()
    photo = _add(ids, _owner(ids), OWNER)
    r = _admin_delete(ids["place"], photo["id"])
    assert r.status_code == 200, r.text
    assert r.json() == {"status": "deleted", "id": photo["id"]}
    assert _row(photo["id"]) is None
    jobs = _jobs()
    assert len(jobs) == 1
    reason, keys = jobs[0]
    assert reason == "visit_photo_deleted"
    assert keys == set(main.media_object_keys(photo["image_url"]))
    # the job ran once right after the commit, as the owner's delete does
    assert set(r2.deleted) == keys


def test_the_audit_row_names_the_spot_and_photo_but_never_an_email():
    ids = _setup()
    photo = _add(ids, _owner(ids), OWNER)
    assert _admin_delete(ids["place"], photo["id"]).status_code == 200
    rows = _audits()
    assert len(rows) == 1
    actor, target, detail, severity = rows[0]
    assert actor == ADMIN
    assert target == "Lighthouse Point"
    assert detail == f"photo #{photo['id']}"
    assert severity == "warning"
    for field in (target, detail):
        assert OWNER not in field and "@" not in field


def test_a_photo_named_under_the_wrong_spot_is_a_404_and_is_kept():
    ids = _setup()
    photo = _add(ids, _owner(ids), OWNER)
    r = _admin_delete(ids["elsewhere"], photo["id"])
    assert r.status_code == 404
    assert _admin_delete(ids["place"], photo["id"] + 999).status_code == 404
    assert _admin_delete(ids["place"] + 999, photo["id"]).status_code == 404
    assert _row(photo["id"]) is not None
    assert _jobs() == []
    assert _audits() == []


@pytest.mark.parametrize("who", ["nobody", "owner", "other"])
def test_a_non_admin_cannot_delete_or_list(who):
    ids = _setup()
    photo = _add(ids, _owner(ids), OWNER)
    headers = {"nobody": {}, "owner": _owner(ids), "other": _other(ids)}[who]
    r = _admin_delete(ids["place"], photo["id"], headers=headers)
    assert r.status_code in (401, 403), r.text
    r = client.get(f"/api/admin/places/{ids['place']}/photos", headers=headers)
    assert r.status_code in (401, 403), r.text
    assert _row(photo["id"]) is not None
    assert _jobs() == []


def test_the_travellers_other_photos_are_untouched():
    ids = _setup()
    first = _add(ids, _owner(ids), OWNER, colour=(1, 2, 3))
    second = _add(ids, _owner(ids), OWNER, colour=(40, 50, 60))
    there = _add(ids, _owner(ids), OWNER, place=ids["elsewhere"])
    theirs = _add(ids, _other(ids), OTHER, colour=(70, 80, 90))
    assert _admin_delete(ids["place"], first["id"]).status_code == 200
    for kept in (second, there, theirs):
        assert _row(kept["id"]) is not None
    (_, keys), = _jobs()
    assert keys == set(main.media_object_keys(first["image_url"]))


def test_the_public_list_no_longer_shows_the_deleted_photo():
    ids = _setup()
    gone = _add(ids, _owner(ids), OWNER, colour=(1, 2, 3))
    kept = _add(ids, _other(ids), OTHER, colour=(40, 50, 60))
    assert _admin_delete(ids["place"], gone["id"]).status_code == 200
    r = client.get(f"/api/app/places/{ids['place']}/photos")
    assert r.status_code == 200, r.text
    assert [p["id"] for p in r.json()] == [kept["id"]]


def test_a_second_delete_of_the_same_photo_is_a_404():
    ids = _setup()
    photo = _add(ids, _owner(ids), OWNER)
    assert _admin_delete(ids["place"], photo["id"]).status_code == 200
    assert _admin_delete(ids["place"], photo["id"]).status_code == 404
    assert len(_jobs()) == 1
    assert len(_audits()) == 1


# ── list ─────────────────────────────────────────────────────────────────────

def test_the_admin_list_is_newest_first_with_no_email():
    ids = _setup()
    first = _add(ids, _owner(ids), OWNER, colour=(1, 2, 3))
    second = _add(ids, _other(ids), OTHER, colour=(40, 50, 60))
    _add(ids, _owner(ids), OWNER, place=ids["elsewhere"])
    r = client.get(f"/api/admin/places/{ids['place']}/photos", headers=_admin())
    assert r.status_code == 200, r.text
    body = r.json()
    assert [p["id"] for p in body] == [second["id"], first["id"]]
    assert body[0]["user_id"] == ids["other"]
    assert body[1]["user_id"] == ids["owner"]
    assert body[1]["image_url"] == first["image_url"]
    for p in body:
        assert set(p) == {"id", "image_url", "created_at", "user_id"}
        assert p["created_at"]
    assert "@" not in r.text


@pytest.mark.parametrize("status", ["pending", "rejected"])
def test_the_admin_list_includes_spots_nobody_else_may_see(status):
    ids = _setup()
    photo = _add(ids, _owner(ids), OWNER)
    db = main.SessionLocal()
    db.query(main.Place).filter(main.Place.id == ids["place"]).update(
        {main.Place.status: status})
    db.commit()
    db.close()
    r = client.get(f"/api/admin/places/{ids['place']}/photos", headers=_admin())
    assert r.status_code == 200, r.text
    assert [p["id"] for p in r.json()] == [photo["id"]]
    assert _admin_delete(ids["place"], photo["id"]).status_code == 200
    assert _row(photo["id"]) is None


def test_the_admin_list_of_a_missing_spot_is_a_404():
    _setup()
    r = client.get("/api/admin/places/987654/photos", headers=_admin())
    assert r.status_code == 404


def test_the_admin_list_of_a_spot_without_photos_is_empty():
    ids = _setup()
    r = client.get(f"/api/admin/places/{ids['place']}/photos", headers=_admin())
    assert r.status_code == 200
    assert r.json() == []


# ── the owner's own delete, after the refactor ──────────────────────────────

def test_the_owner_delete_still_queues_and_answers_the_same():
    ids = _setup()
    photo = _add(ids, _owner(ids), OWNER)
    r = client.delete(f"/api/app/places/{ids['place']}/photos/{photo['id']}",
                      headers=_owner(ids))
    assert r.status_code == 200, r.text
    assert r.json() == {"status": "deleted", "id": photo["id"]}
    (reason, keys), = _jobs()
    assert reason == "visit_photo_deleted"
    assert keys == set(main.media_object_keys(photo["image_url"]))
    assert _audits() == [], "the owner's own delete is not an admin action"
