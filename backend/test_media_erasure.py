"""Photo erasure is recorded as complete only when the bytes are really gone.

Owner report, 2026-11-20: account purge called delete_upload(), which swallowed
every error from Cloudflare R2, then deleted the rows that named the photos and
stamped the account purged. A failed delete left the original and its
thumbnails in the bucket, reachable at their media URL, with nothing left in
the database that remembered their keys. A successful one still left
Cloudflare's cached copy, stored for a year as `immutable`.

Now every path that drops the last reference to a personal object writes a
media_deletion_jobs row holding the exact keys, in the same transaction. A
worker deletes them (a 404 counts as done), purges the CDN copies, and only
then closes the job; an account counts as fully purged only when its jobs are
closed. These tests stub R2 and the CDN, so nothing here reaches either.

Same DB hazard as the other API tests: import `main` only after
GOYO_DATABASE_URL points at a scratch file -- and the R2 vars are blanked,
because backend/.env holds real credentials and load_dotenv() would read them.
"""
import io
import json
import os
import sys
from datetime import datetime, timedelta

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_media_erasure.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _var in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
             "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
             "GOYO_R2_PUBLIC_BASE", "GOYO_CF_ZONE_ID", "GOYO_CF_PURGE_TOKEN"):
    os.environ[_var] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
import cdn_purge  # noqa: E402
from botocore.exceptions import ClientError  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from PIL import Image  # noqa: E402

client = TestClient(main.app)
PUBLIC_BASE = "https://media.example.test"
YEAR = "public, max-age=31536000, immutable"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── stubs ────────────────────────────────────────────────────────────────────

def _client_error(code, status):
    return ClientError({"Error": {"Code": code, "Message": code},
                        "ResponseMetadata": {"HTTPStatusCode": status}},
                       "DeleteObject")


class FakeR2:
    """Records every call. `fail` maps a key (or "*") to the exception its
    delete raises; a key missing from it deletes cleanly."""

    def __init__(self):
        self.puts = []
        self.deleted = []
        self.fail = {}

    def put_object(self, **kw):
        self.puts.append(kw)

    def delete_object(self, Bucket, Key):
        exc = self.fail.get(Key, self.fail.get("*"))
        if exc is not None:
            raise exc
        self.deleted.append(Key)


class FakeCdn:
    def __init__(self):
        self.on = True
        self.purged = []
        self.error = None

    def configured(self):
        return self.on

    def purge_urls(self, urls):
        if self.error is not None:
            raise self.error
        self.purged.extend(urls)


@pytest.fixture
def r2(monkeypatch):
    fake = FakeR2()
    monkeypatch.setattr(main, "_USE_R2", True)
    monkeypatch.setattr(main, "_r2_client", lambda: fake)
    monkeypatch.setattr(main, "R2_BUCKET", "test-bucket")
    monkeypatch.setattr(main, "R2_PUBLIC_BASE", PUBLIC_BASE)
    return fake


@pytest.fixture
def cdn(monkeypatch):
    fake = FakeCdn()
    monkeypatch.setattr(main.cdn_purge, "configured", fake.configured)
    monkeypatch.setattr(main.cdn_purge, "purge_urls", fake.purge_urls)
    return fake


@pytest.fixture(autouse=True)
def _no_background_sweeps(monkeypatch):
    """main starts its maintenance thread at import, and it wakes within a
    minute: mid-test it would purge these accounts and run these jobs against
    the stubs. It looks both functions up on every loop, so this idles it."""
    monkeypatch.setattr(main, "run_scheduled_maintenance", lambda force=False: {})
    monkeypatch.setattr(main, "run_media_deletion_sweep", lambda: {})


@pytest.fixture(autouse=True)
def _clean_db():
    db = main.SessionLocal()
    for model in (main.MediaDeletionJob, main.AuditLog, main.ConnectMessage,
                  main.ConnectMatch, main.ConnectProfile, main.VisitPhoto,
                  main.PlaceVisit, main.Highlight, main.Place,
                  main.DeletedAccount, main.User):
        db.query(model).delete()
    db.commit()
    db.close()
    yield


# ── fixtures ─────────────────────────────────────────────────────────────────

def _variants(name):
    stem = name.rsplit(".", 1)[0]
    return {name, f"{stem}_md.webp", f"{stem}_th.webp"}


def _account(db, email="gone@x.com", days_ago=40):
    """A deleted account past its restore window, holding one of every kind of
    personal media: avatar, Connect photo, visit photo, voice clip."""
    gone = main.User(user_name="Gone", email=email, password="x", role="User",
                     status="Deleted", joined="2026-01-01",
                     profile_image_url="/uploads/avatar1.jpg")
    db.add(gone)
    db.add(main.ConnectProfile(user_email=email, display_name="Gone",
                               main_image_url="/uploads/connect1.png"))
    place = main.Place(place_name="Spot", latitude=1.0, longitude=1.0,
                       description="x", rating=0, num_ratings=0,
                       status="approved", created_at="2026-01-01")
    db.add(place)
    db.flush()
    # Owned by the account, as the photo route writes it.
    db.add(main.VisitPhoto(user_email=email, place_id=place.id,
                           image_url="/uploads/visit1.webp",
                           created_at="2026-01-01", user_id=gone.id,
                           owner_state="owned"))
    match = main.ConnectMatch(user_a=email, user_b="zz@x.com",
                              created_at="2026-01-01")
    db.add(match)
    db.flush()
    db.add(main.ConnectMessage(match_id=match.id, sender_email=email, text="",
                               created_at="2026-01-01 00:00:00",
                               audio_url=f"/uploads/voice/{match.id}-abc.bin"))
    deleted_at = (datetime.now() - timedelta(days=days_ago)).isoformat()
    # Filed against the account, as _soft_delete_account files it.
    rec = main.DeletedAccount(email=email, user_name="Gone", user_id=gone.id,
                              deleted_at=deleted_at)
    db.add(rec)
    db.commit()
    return rec, match.id


def _expected_keys(match_id):
    return (_variants("avatar1.jpg") | _variants("connect1.png")
            | _variants("visit1.webp") | {f"voice/{match_id}-abc.bin"})


def _job(db):
    jobs = db.query(main.MediaDeletionJob).all()
    assert len(jobs) == 1, f"expected one deletion job, found {len(jobs)}"
    return jobs[0]


def _make_due(db, job):
    job.next_attempt_at = "2000-01-01 00:00:00"
    db.commit()


# ── keys ─────────────────────────────────────────────────────────────────────

def test_an_image_url_names_its_original_and_both_thumbnails():
    assert set(main.media_object_keys("/uploads/abc.jpg")) == _variants("abc.jpg")


def test_a_voice_url_names_its_one_object_under_voice():
    assert main.media_object_keys("/uploads/voice/7-abc.bin") == ["voice/7-abc.bin"]


@pytest.mark.parametrize("url", [None, "", "https://lh3.googleusercontent.com/a/x",
                                 "/uploads/", "/uploads/voice/../x.jpg",
                                 "/uploads/../secret"])
def test_nothing_outside_our_uploads_is_ever_queued(url):
    assert main.media_object_keys(url) == []


# ── the purge: references and job in one transaction ───────────────────────

def test_purge_writes_the_exact_keys_and_touches_no_storage(r2):
    db = main.SessionLocal()
    rec, match_id = _account(db)
    main.purge_personal_data(db, rec.email, main._account_id(db, rec.email))

    job = _job(db)
    assert set(json.loads(job.keys)) == _expected_keys(match_id)
    assert job.status == "pending"
    assert job.deleted_account_id == rec.id
    assert db.query(main.User).count() == 0
    assert db.query(main.VisitPhoto).count() == 0
    # The bytes are the worker's job, after the commit: deleting them inside the
    # purge is what lost them when R2 failed.
    assert r2.deleted == []
    db.close()


def test_a_purge_that_fails_to_commit_keeps_both_the_rows_and_no_job(r2, monkeypatch):
    db = main.SessionLocal()
    rec, _ = _account(db)
    email, rec_id = rec.email, rec.id

    def boom():
        raise RuntimeError("database went away")
    monkeypatch.setattr(db, "commit", boom)
    with pytest.raises(RuntimeError):
        main.purge_personal_data(db, email, main._account_id(db, email))
    db.rollback()
    monkeypatch.undo()

    check = main.SessionLocal()
    assert check.query(main.User).filter(main.User.email == email).count() == 1
    assert check.query(main.VisitPhoto).count() == 1
    assert check.query(main.MediaDeletionJob).count() == 0
    assert r2.deleted == [], "nothing may be deleted for a purge that never happened"
    check.close()
    db.close()


def test_an_object_another_row_still_shows_is_not_queued(r2):
    db = main.SessionLocal()
    rec, match_id = _account(db)
    # A spot photo promoted from this traveller's visit photo: same object.
    db.query(main.Place).update({main.Place.image_url: "/uploads/visit1.webp"})
    db.commit()
    main.purge_personal_data(db, rec.email, main._account_id(db, rec.email))
    keys = set(json.loads(_job(db).keys))
    assert not (keys & _variants("visit1.webp")), "the spot's photo must survive"
    assert keys == _expected_keys(match_id) - _variants("visit1.webp")
    db.close()


# ── the worker ───────────────────────────────────────────────────────────────

def test_an_r2_error_leaves_the_job_queued_and_the_account_not_fully_purged(r2, cdn):
    db = main.SessionLocal()
    rec, match_id = _account(db)
    main.run_deletion_maintenance(db)
    db.refresh(rec)
    assert rec.purged_at, "the rows are erased on schedule as before"

    r2.fail["*"] = _client_error("InternalError", 500)
    result = main.run_media_deletion_jobs(db)
    job = _job(db)
    assert job.status == "pending"
    assert set(json.loads(job.keys)) == _expected_keys(match_id)
    assert job.attempts == 1
    assert job.last_error and "InternalError" in job.last_error
    assert job.next_attempt_at > main._now_str(), "backed off, not hot-looping"
    assert job.completed_at is None
    assert result["failed"] == 1
    assert main.account_media_state(db, rec) == "pending"
    assert cdn.purged == [], "no CDN purge while the bytes are still there"
    db.close()


def test_a_partial_failure_keeps_only_the_keys_that_are_left(r2, cdn):
    db = main.SessionLocal()
    rec, match_id = _account(db)
    main.purge_personal_data(db, rec.email, main._account_id(db, rec.email))
    r2.fail["avatar1_th.webp"] = _client_error("SlowDown", 503)
    main.run_media_deletion_jobs(db)
    job = _job(db)
    assert json.loads(job.keys) == ["avatar1_th.webp"]
    assert job.status == "pending"
    db.close()


def test_a_job_is_not_retried_before_its_backoff_ends(r2, cdn):
    db = main.SessionLocal()
    rec, _ = _account(db)
    main.purge_personal_data(db, rec.email, main._account_id(db, rec.email))
    r2.fail["*"] = _client_error("InternalError", 500)
    main.run_media_deletion_jobs(db)
    r2.fail.clear()
    main.run_media_deletion_jobs(db)
    assert r2.deleted == []
    assert _job(db).attempts == 1
    db.close()


def test_the_backoff_grows_and_is_capped_at_a_day():
    assert main._media_retry_delay(1) == timedelta(minutes=5)
    assert main._media_retry_delay(2) == timedelta(minutes=10)
    assert main._media_retry_delay(3) == timedelta(minutes=20)
    assert main._media_retry_delay(40) == timedelta(hours=24)


def test_a_retry_succeeds_then_the_cdn_is_purged_then_the_job_closes(r2, cdn):
    db = main.SessionLocal()
    rec, match_id = _account(db)
    main.run_deletion_maintenance(db)
    r2.fail["*"] = _client_error("InternalError", 500)
    main.run_media_deletion_jobs(db)

    r2.fail.clear()
    _make_due(db, _job(db))
    result = main.run_media_deletion_jobs(db)
    job = _job(db)
    db.refresh(job)
    assert set(r2.deleted) == _expected_keys(match_id)
    assert set(cdn.purged) == {f"{PUBLIC_BASE}/{k}" for k in _expected_keys(match_id)}
    assert job.status == "done"
    assert json.loads(job.keys) == []
    assert job.completed_at
    assert result["done"] == 1
    db.refresh(rec)
    assert main.account_media_state(db, rec) == "erased"
    assert db.query(main.AuditLog).filter(
        main.AuditLog.action == "account_media_erased").count() == 1
    db.close()


@pytest.mark.parametrize("exc", [_client_error("NoSuchKey", 404),
                                 _client_error("404", 404),
                                 _client_error("NotFound", 404)])
def test_an_object_that_is_already_gone_counts_as_deleted(r2, cdn, exc):
    db = main.SessionLocal()
    rec, _ = _account(db)
    main.purge_personal_data(db, rec.email, main._account_id(db, rec.email))
    r2.fail["*"] = exc
    main.run_media_deletion_jobs(db)
    job = _job(db)
    assert json.loads(job.keys) == []
    assert job.status == "done"
    assert job.attempts == 0
    db.close()


def test_without_cdn_credentials_the_job_waits_after_storage(r2, cdn):
    db = main.SessionLocal()
    rec, match_id = _account(db)
    main.run_deletion_maintenance(db)
    cdn.on = False
    main.run_media_deletion_jobs(db)
    job = _job(db)
    assert set(r2.deleted) == _expected_keys(match_id), "storage still goes at once"
    assert job.status == "cdn_pending"
    assert job.completed_at is None
    db.refresh(rec)
    assert main.account_media_state(db, rec) == "pending", \
        "a cached copy can still be served, so this is not erased yet"

    cdn.on = True
    main.run_media_deletion_jobs(db)
    db.refresh(job)
    assert job.status == "done"
    assert main.account_media_state(db, rec) == "erased"
    db.close()


def test_a_failed_cdn_purge_is_retried_with_backoff(r2, cdn):
    db = main.SessionLocal()
    rec, _ = _account(db)
    main.purge_personal_data(db, rec.email, main._account_id(db, rec.email))
    cdn.error = cdn_purge.CdnPurgeError("rate limited")
    main.run_media_deletion_jobs(db)
    job = _job(db)
    assert job.status == "cdn_pending"
    assert job.attempts == 1
    assert job.next_attempt_at > main._now_str()
    cdn.error = None
    _make_due(db, job)
    main.run_media_deletion_jobs(db)
    db.refresh(job)
    assert job.status == "done"
    db.close()


def test_local_disk_jobs_close_after_storage_with_no_cdn_step(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    os.makedirs("uploads/voice")
    for k in ("a.jpg", "a_md.webp", "a_th.webp"):
        (tmp_path / "uploads" / k).write_bytes(b"x")
    db = main.SessionLocal()
    main.enqueue_media_deletion(db, ["/uploads/a.jpg"], reason="test")
    db.commit()
    main.run_media_deletion_jobs(db)
    assert os.listdir("uploads") == ["voice"]
    assert _job(db).status == "done"
    db.close()


def test_a_purged_account_with_no_media_is_erased(r2, cdn):
    db = main.SessionLocal()
    bare = main.User(user_name="Bare", email="bare@x.com", password="x",
                     role="User", status="Deleted", joined="2026-01-01")
    db.add(bare)
    db.flush()
    rec = main.DeletedAccount(email="bare@x.com", user_name="Bare", user_id=bare.id,
                              deleted_at=(datetime.now() - timedelta(days=40)).isoformat())
    db.add(rec)
    db.commit()
    assert main.account_media_state(db, rec) == "not_purged"
    main.run_deletion_maintenance(db)
    db.refresh(rec)
    # An empty job still records the purge, so "no job" can mean "purged
    # before jobs existed" (unverified) rather than "nothing to delete".
    job = _job(db)
    assert json.loads(job.all_keys) == []
    assert main.account_media_state(db, rec) == "pending"
    main.run_media_deletion_jobs(db)
    db.refresh(job)
    assert job.status == "done", "nothing stored, nothing cached"
    assert cdn.purged == []
    assert main.account_media_state(db, rec) == "erased"
    db.close()


def test_an_account_purged_before_jobs_existed_reads_unverified():
    db = main.SessionLocal()
    rec = main.DeletedAccount(email="old@x.com", user_name="Old",
                              deleted_at="2026-09-01T00:00:00",
                              purged_at="2026-10-01T00:00:00")
    db.add(rec)
    db.commit()
    assert main.account_media_state(db, rec) == "unverified"
    db.close()


def test_the_erased_audit_is_written_even_before_purged_at_is_stamped(r2, cdn):
    """purge_personal_data commits its job before run_deletion_maintenance
    stamps purged_at; a worker can finish the job in between."""
    db = main.SessionLocal()
    rec, _ = _account(db)
    main.purge_personal_data(db, rec.email, main._account_id(db, rec.email))
    main.run_media_deletion_jobs(db)
    assert _job(db).status == "done"
    assert db.query(main.AuditLog).filter(
        main.AuditLog.action == "account_media_erased").count() == 1
    db.close()


def test_accounts_not_fully_purged_are_named(r2, cdn):
    db = main.SessionLocal()
    rec, _ = _account(db)
    main.run_deletion_maintenance(db)
    r2.fail["*"] = _client_error("InternalError", 500)
    main.run_media_deletion_jobs(db)
    assert main.accounts_with_media_pending(db) == ["gone@x.com"]
    r2.fail.clear()
    _make_due(db, _job(db))
    main.run_media_deletion_jobs(db)
    assert main.accounts_with_media_pending(db) == []
    db.close()


def test_a_job_another_worker_just_failed_is_not_retried_early(r2, cdn):
    """The worker reads due ids before taking each job's lock; under the lock
    it must re-read the backoff another worker may have set meanwhile."""
    db = main.SessionLocal()
    job = main.enqueue_media_deletion(db, ["/uploads/x1.jpg"], reason="test")
    job.next_attempt_at = "2999-01-01 00:00:00"
    db.commit()
    assert main.process_media_deletion_job(db, job.id) == "busy"
    assert r2.deleted == []
    db.close()


def test_a_non_dict_error_response_is_not_mistaken_for_not_found():
    class Odd(Exception):
        response = object()
    assert main._storage_not_found(Odd()) is False


# ── other paths that let go of personal media ──────────────────────────────

def test_voice_expiry_queues_the_clip_in_the_same_commit(r2):
    db = main.SessionLocal()
    rec, match_id = _account(db)
    assert main.expire_voice_notes(db) == 1
    job = _job(db)
    assert json.loads(job.keys) == [f"voice/{match_id}-abc.bin"]
    assert job.deleted_account_id is None
    msg = db.query(main.ConnectMessage).first()
    assert msg.audio_url is None
    db.close()


def test_release_upload_queues_what_no_row_still_uses(r2, cdn):
    db = main.SessionLocal()
    main.release_upload("/uploads/free1.jpg")
    assert set(r2.deleted) == _variants("free1.jpg"), "storage goes at once"
    assert _job(db).status == "cdn_pending", "the CDN purge is the worker's"
    main.run_media_deletion_jobs(db)
    assert _job(db).status == "done"
    assert set(cdn.purged) == {f"{PUBLIC_BASE}/{k}" for k in _variants("free1.jpg")}
    db.close()


def test_release_upload_keeps_a_file_another_row_shows(r2, cdn):
    db = main.SessionLocal()
    db.add(main.Place(place_name="Spot", latitude=1.0, longitude=1.0,
                      description="x", rating=0, num_ratings=0, status="approved",
                      created_at="2026-01-01", image_url="/uploads/kept1.jpg"))
    db.commit()
    main.release_upload("/uploads/kept1.jpg")
    assert r2.deleted == []
    assert db.query(main.MediaDeletionJob).count() == 0
    db.close()


# ── cache policy ─────────────────────────────────────────────────────────────

class _Upload:
    def __init__(self, raw):
        self.file = io.BytesIO(raw)


def _jpeg_bytes():
    buf = io.BytesIO()
    Image.new("RGB", (900, 600), (10, 120, 200)).save(buf, "JPEG")
    return buf.getvalue()


def _auth(email):
    return {"Authorization": f"Bearer {main.create_session_token(email)}"}


def test_a_personal_photo_is_cached_for_a_day_not_a_year(r2):
    main.save_upload_image(_Upload(_jpeg_bytes()), personal=True)
    assert len(r2.puts) == 3, "original + _md + _th"
    for put in r2.puts:
        assert put["CacheControl"] == main.PERSONAL_MEDIA_CACHE_CONTROL
    assert main.PERSONAL_MEDIA_CACHE_CONTROL == "public, max-age=86400"


def test_a_public_place_photo_keeps_the_year_long_cache(r2):
    main.save_upload_image(_Upload(_jpeg_bytes()))
    assert {p["CacheControl"] for p in r2.puts} == {YEAR}


def test_a_replaced_avatar_is_stored_short_lived_and_its_old_keys_are_queued(r2, cdn):
    db = main.SessionLocal()
    db.add(main.User(user_name="Ann", email="ann@x.com", password="x", role="User",
                     status="Active", joined="2026-01-01",
                     profile_image_url="/uploads/oldavatar.jpg"))
    db.commit()
    r2.fail["*"] = _client_error("InternalError", 500)
    r = client.post("/api/app/user/profile-image", data={"email": "ann@x.com"},
                    files={"file": ("a.jpg", _jpeg_bytes(), "image/jpeg")},
                    headers=_auth("ann@x.com"))
    assert r.status_code == 200
    assert {p["CacheControl"] for p in r2.puts} == {main.PERSONAL_MEDIA_CACHE_CONTROL}
    job = _job(db)
    assert set(json.loads(job.keys)) == _variants("oldavatar.jpg")
    assert job.status == "pending", "the failed inline attempt is retried later"
    db.close()


def test_a_replaced_connect_photo_is_short_lived_and_queued(r2, cdn):
    db = main.SessionLocal()
    db.add(main.User(user_name="Bo", email="bo@x.com", password="x", role="User",
                     status="Active", joined="2026-01-01"))
    db.add(main.ConnectProfile(user_email="bo@x.com", display_name="Bo",
                               profile_image_url="/uploads/oldconnect.jpg"))
    db.commit()
    r = client.post("/api/connect/profile/bo@x.com/image?category=profile",
                    files={"file": ("a.jpg", _jpeg_bytes(), "image/jpeg")},
                    headers=_auth("bo@x.com"))
    assert r.status_code == 200, r.text
    assert {p["CacheControl"] for p in r2.puts} == {main.PERSONAL_MEDIA_CACHE_CONTROL}
    assert set(r2.deleted) == _variants("oldconnect.jpg")
    # The request never waits on Cloudflare; the worker purges.
    assert cdn.purged == []
    assert _job(db).status == "cdn_pending"
    main.run_media_deletion_jobs(db)
    assert _job(db).status == "done"
    db.close()


def test_a_visit_photo_is_short_lived(r2):
    db = main.SessionLocal()
    db.add(main.User(user_name="Cy", email="cy@x.com", password="x", role="User",
                     status="Active", joined="2026-01-01"))
    place = main.Place(place_name="Spot", latitude=1.0, longitude=1.0,
                       description="x", rating=0, num_ratings=0, status="approved",
                       created_at="2026-01-01")
    db.add(place)
    db.flush()
    db.add(main.PlaceVisit(user_email="cy@x.com", place_id=place.id,
                           visited_at="2026-01-02",
                           user_id=main._account_id(db, "cy@x.com"),
                           owner_state="owned"))
    db.commit()
    r = client.post(f"/api/app/places/{place.id}/photos",
                    data={"user_email": "cy@x.com"},
                    files={"file": ("a.jpg", _jpeg_bytes(), "image/jpeg")},
                    headers=_auth("cy@x.com"))
    assert r.status_code == 200, r.text
    assert {p["CacheControl"] for p in r2.puts} == {main.PERSONAL_MEDIA_CACHE_CONTROL}
    db.close()


# ── the Cloudflare client ────────────────────────────────────────────────────

def test_cdn_purge_is_off_until_both_variables_are_set(monkeypatch):
    monkeypatch.setattr(cdn_purge, "ZONE_ID", "")
    monkeypatch.setattr(cdn_purge, "API_TOKEN", "tok")
    assert not cdn_purge.configured()
    monkeypatch.setattr(cdn_purge, "ZONE_ID", "zone")
    assert cdn_purge.configured()


class _Resp:
    def __init__(self, ok=True, status=200):
        self.status_code = status
        self._ok = ok

    def json(self):
        return {"success": self._ok, "errors": [] if self._ok else [{"code": 1134}]}


def test_cdn_purge_posts_files_in_batches_of_one_hundred(monkeypatch):
    calls = []
    monkeypatch.setattr(cdn_purge, "ZONE_ID", "zone1")
    monkeypatch.setattr(cdn_purge, "API_TOKEN", "tok1")
    monkeypatch.setattr(cdn_purge.requests, "post",
                        lambda url, **kw: calls.append((url, kw)) or _Resp())
    urls = [f"{PUBLIC_BASE}/k{i}.jpg" for i in range(205)]
    cdn_purge.purge_urls(urls)
    assert [len(kw["json"]["files"]) for _, kw in calls] == [100, 100, 5]
    url, kw = calls[0]
    assert url == "https://api.cloudflare.com/client/v4/zones/zone1/purge_cache"
    assert kw["headers"]["Authorization"] == "Bearer tok1"
    assert kw["timeout"]


def test_cdn_purge_raises_when_cloudflare_refuses(monkeypatch):
    monkeypatch.setattr(cdn_purge, "ZONE_ID", "zone1")
    monkeypatch.setattr(cdn_purge, "API_TOKEN", "tok1")
    monkeypatch.setattr(cdn_purge.requests, "post",
                        lambda url, **kw: _Resp(ok=False, status=429))
    with pytest.raises(cdn_purge.CdnPurgeError):
        cdn_purge.purge_urls([f"{PUBLIC_BASE}/a.jpg"])


# ── the read-only reconciliation report ──────────────────────────────────────

def test_the_reconciliation_report_lists_only_what_no_row_holds():
    import reconcile_media
    from datetime import timezone
    db = main.SessionLocal()
    db.add(main.User(user_name="Ann", email="ann@x.com", password="x", role="User",
                     status="Active", joined="2026-01-01",
                     profile_image_url="/uploads/u1.jpg"))
    db.add(main.Place(place_name="Spot", latitude=1.0, longitude=1.0,
                      description="x", rating=0, num_ratings=0, status="approved",
                      created_at="2026-01-01",
                      image_url="https://media.goyonders.com/p1.png"))
    db.add(main.ConnectMessage(match_id=9, sender_email="ann@x.com", text="",
                               created_at="2026-01-01 00:00:00",
                               audio_url="/uploads/voice/9-kept.bin"))
    db.add(main.AuditLog(created_at="2026-01-01", actor="admin@x.com",
                         action="admin_upload", target="/uploads/a1.jpg"))
    main.enqueue_media_deletion(db, ["/uploads/q1.jpg"], reason="test")
    db.commit()
    db.close()

    now = datetime(2026, 11, 20, tzinfo=timezone.utc)
    old = now - timedelta(days=30)
    objects = {k: (10, old) for k in (
        "u1.jpg", "u1_md.webp", "u1_th.webp", "p1.png", "p1_th.webp",
        "orphan.jpg", "orphan_md.webp", "orphan_th.webp", "voice/9-kept.bin",
        "voice/9-gone.bin", "a1.jpg", "q1.jpg", "q1_th.webp")}
    objects["new.jpg"] = (10, now - timedelta(hours=1))

    with main.engine.connect() as conn:
        rows = reconcile_media.classify(
            objects, reconcile_media.referenced_groups(conn),
            reconcile_media.queued_groups(conn),
            reconcile_media.admin_upload_groups(conn), now)
    kinds = {r["group"]: r["kind"] for r in rows}
    assert kinds == {"orphan": "unattributed", "voice/9-gone.bin": "voice",
                     "a1": "admin_upload", "q1": "queued", "new": "in_flight"}
    orphan = next(r for r in rows if r["group"] == "orphan")
    assert orphan["keys"] == "orphan.jpg orphan_md.webp orphan_th.webp"
    assert orphan["bytes"] == 30


def test_the_reconciliation_script_never_deletes():
    """It may list the bucket and read the database, nothing else."""
    src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                            "reconcile_media.py"), encoding="utf-8").read()
    import re
    for forbidden in ("delete_object", "DELETE ", "UPDATE ", "INSERT ",
                      "put_object", "copy_object"):
        assert forbidden not in src, forbidden
    assert not re.search(r"^\s*(import main\b|from main\b)", src, re.M), \
        "importing main runs the schema setup and the coin backfill"
