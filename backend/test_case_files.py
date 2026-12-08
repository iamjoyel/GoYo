"""Evidence and support-chat attachments (case_files).

A file a traveller sends with a report, or in a support conversation, is
private: it is re-encoded (metadata gone), sealed with key_service under a key
bound to its own storage name, and kept where the public CDN only ever serves
ciphertext. These tests pin the sealing, the storage, who may read a file, and
how the bytes are cleaned before they are stored.
"""
import io
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_case_files.db")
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

import key_service  # noqa: E402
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


# ── sealing ──────────────────────────────────────────────────────────────────

def test_a_sealed_file_opens_under_its_own_name():
    raw = b"\xff\xd8\xff" + os.urandom(2048)
    blob = key_service.seal_file("evidence/abc.bin", raw)
    assert isinstance(blob, bytes)
    assert raw not in blob
    assert key_service.open_file("evidence/abc.bin", blob) == raw


def test_a_sealed_file_moved_to_another_name_opens_nothing():
    blob = key_service.seal_file("evidence/abc.bin", b"secret picture")
    assert key_service.open_file("evidence/xyz.bin", blob) is None


def test_a_tampered_or_truncated_file_opens_nothing():
    blob = bytearray(key_service.seal_file("evidence/abc.bin", b"secret picture"))
    blob[-1] ^= 0x01
    assert key_service.open_file("evidence/abc.bin", bytes(blob)) is None
    assert key_service.open_file("evidence/abc.bin", b"short") is None
    assert key_service.open_file("evidence/abc.bin", b"") is None


def test_two_seals_of_the_same_bytes_differ():
    # A fresh nonce each time: identical screenshots must not produce
    # identical objects in the bucket.
    a = key_service.seal_file("evidence/abc.bin", b"same")
    b = key_service.seal_file("evidence/abc.bin", b"same")
    assert a != b


# ── storing and reading ──────────────────────────────────────────────────────

ME = "cfile_me@x.com"
OTHER = "cfile_other@x.com"
SUPER = "cfile_super@x.com"          # admin_role NULL: a Super Admin
AGENT = "cfile_agent@x.com"
RO = "cfile_ro@x.com"


@pytest.fixture(autouse=True)
def _private_dir(tmp_path, monkeypatch):
    # Local storage goes to a throwaway folder, never a developer's own.
    monkeypatch.setattr(main, "PRIVATE_UPLOAD_DIR", str(tmp_path / "private"))


@pytest.fixture(autouse=True)
def _accounts():
    def clean(db):
        ids = [u.id for u in db.query(main.User).filter(
            main.User.email.like("cfile_%"))]
        db.query(main.CaseFile).filter(
            main.CaseFile.uploader_id.in_(ids or [-1])).delete(
            synchronize_session=False)
        db.query(main.CaseEvent).filter(
            main.CaseEvent.actor.like("cfile_%")).delete(
            synchronize_session=False)
        db.query(main.PhotoReport).filter(
            main.PhotoReport.reporter_id.in_(ids or [-1])).delete(
            synchronize_session=False)
        db.query(main.User).filter(main.User.id.in_(ids or [-1])).delete(
            synchronize_session=False)
        db.commit()

    db = main.SessionLocal()
    clean(db)
    for email, role, admin_role in [
            (ME, "User", None), (OTHER, "User", None),
            (SUPER, "Admin", None), (AGENT, "Admin", "support_agent"),
            (RO, "Admin", "read_only")]:
        db.add(main.User(user_name=email.split("@")[0], email=email,
                         password="x", role=role, status="Active",
                         joined="2026-01-01", admin_role=admin_role))
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()
    yield
    db = main.SessionLocal()
    clean(db)
    db.close()


def _user(email):
    db = main.SessionLocal()
    try:
        u = db.query(main.User).filter(main.User.email == email).first()
        return u.id, u.email_since
    finally:
        db.close()


def _h(email):
    uid, es = _user(email)
    return {"Authorization":
            f"Bearer {main.create_session_token(email, 0, uid=uid, es=es)}"}


def _ha(email):
    return {"Authorization":
            f"Bearer {main.create_session_token(email, amr='otp')}"}


def _jpeg(size=(640, 480), gps=False):
    img = Image.new("RGB", size, (200, 30, 30))
    buf = io.BytesIO()
    if gps:
        exif = Image.Exif()
        exif[0x010F] = "PhoneMaker"                       # Make
        exif[0x8825] = {1: "N", 2: (51.0, 30.0, 0.0),     # GPS
                        3: "W", 4: (0.0, 7.0, 0.0)}
        img.save(buf, "JPEG", exif=exif)
    else:
        img.save(buf, "JPEG")
    return buf.getvalue()


def _gif():
    buf = io.BytesIO()
    Image.new("RGB", (40, 40), (1, 2, 3)).save(buf, "GIF")
    return buf.getvalue()


def _upload(data, headers, path="/api/app/support/files"):
    return client.post(path, files={"file": ("x.jpg", data, "image/jpeg")},
                       headers=headers)


def _row(ref):
    db = main.SessionLocal()
    try:
        return db.query(main.CaseFile).filter(main.CaseFile.ref == ref).first()
    finally:
        db.close()


def test_a_traveller_uploads_an_image_and_gets_a_token_not_an_id():
    r = _upload(_jpeg(), _h(ME))
    assert r.status_code == 200, r.text
    body = r.json()
    assert set(body) == {"file_token", "width", "height", "bytes"}
    assert body["width"] == 640 and body["height"] == 480
    row = _row(body["file_token"])
    assert row.uploader == "traveller"
    assert row.uploader_id == _user(ME)[0] and row.user_id == _user(ME)[0]
    assert row.storage_key.startswith("evidence/") and row.storage_key.endswith(".bin")
    assert row.claimed_at is None and row.deleted_at is None


def test_signed_out_is_a_401():
    assert _upload(_jpeg(), {}).status_code == 401


def test_metadata_and_location_are_gone_and_the_stored_bytes_are_not_an_image():
    sent = _jpeg(gps=True)
    assert Image.open(io.BytesIO(sent)).getexif().get_ifd(0x8825)
    ref = _upload(sent, _h(ME)).json()["file_token"]
    row = _row(ref)
    with open(main._local_object_path(row.storage_key), "rb") as f:
        stored = f.read()
    assert not stored.startswith(b"\xff\xd8")
    with pytest.raises(Exception):
        Image.open(io.BytesIO(stored)).load()
    r = client.get(f"/api/app/support/files/{ref}", headers=_h(ME))
    assert r.status_code == 200
    assert b"PhoneMaker" not in r.content
    back = Image.open(io.BytesIO(r.content))
    assert not back.getexif()
    assert key_service.open_file(row.storage_key, stored) == r.content


def test_a_large_picture_is_scaled_to_2400_px():
    r = _upload(_jpeg(size=(3000, 1500)), _h(ME))
    assert r.status_code == 200, r.text
    assert (r.json()["width"], r.json()["height"]) == (2400, 1200)


def test_a_gif_is_refused():
    r = _upload(_gif(), _h(ME))
    assert r.status_code == 400
    assert "JPEG, PNG or WebP" in r.json()["detail"]


def test_more_than_10_mb_is_refused():
    big = b"\xff\xd8\xff" + b"\0" * (10 * 1024 * 1024)
    r = _upload(big, _h(ME))
    assert r.status_code == 400
    assert "10 MB" in r.json()["detail"]


def test_the_evidence_route_takes_a_body_bigger_than_the_usual_cap():
    body = b"\xff\xd8\xff" + b"\0" * int(9.5 * 1024 * 1024)
    r = _upload(body, _h(ME))
    assert r.status_code == 400          # reached the route: not a valid image
    r = client.post("/api/app/places/1/photos",
                    files={"file": ("x.jpg", body, "image/jpeg")},
                    headers=_h(ME))
    assert r.status_code == 413          # everything else keeps its 9 MB cap


def test_uploads_are_rationed_per_account():
    small = _jpeg(size=(64, 64))
    for _ in range(main.CASE_FILE_UPLOADS_PER_HOUR):
        assert _upload(small, _h(ME)).status_code == 200
    assert _upload(small, _h(ME)).status_code == 429


def test_the_uploader_reads_their_file_privately():
    ref = _upload(_jpeg(), _h(ME)).json()["file_token"]
    r = client.get(f"/api/app/support/files/{ref}", headers=_h(ME))
    assert r.status_code == 200
    assert r.headers["content-type"] == "image/jpeg"
    assert r.headers["cache-control"] == "private, no-store"
    assert r.headers["x-content-type-options"] == "nosniff"


def test_nobody_else_can_read_a_travellers_file():
    ref = _upload(_jpeg(), _h(ME)).json()["file_token"]
    assert client.get(f"/api/app/support/files/{ref}",
                      headers=_h(OTHER)).status_code == 404
    assert client.get(f"/api/app/support/files/{ref}").status_code == 401
    assert client.get("/api/app/support/files/not-a-real-ref",
                      headers=_h(ME)).status_code == 404


def test_an_admin_file_reaches_a_traveller_only_once_sent_to_them():
    r = _upload(_jpeg(), _ha(SUPER), "/api/admin/support/files")
    assert r.status_code == 200, r.text
    ref = r.json()["file_token"]
    row = _row(ref)
    assert row.uploader == "admin" and row.user_id is None
    assert client.get(f"/api/app/support/files/{ref}",
                      headers=_h(ME)).status_code == 404
    db = main.SessionLocal()
    db.query(main.CaseFile).filter(main.CaseFile.ref == ref).update(
        {main.CaseFile.user_id: _user(ME)[0],
         main.CaseFile.claimed_at: "2026-12-06T10:00:00"})
    db.commit()
    db.close()
    assert client.get(f"/api/app/support/files/{ref}",
                      headers=_h(ME)).status_code == 200
    assert client.get(f"/api/app/support/files/{ref}",
                      headers=_h(OTHER)).status_code == 404


def test_evidence_needs_evidence_view_and_each_admin_view_is_on_the_timeline():
    ref = _upload(_jpeg(), _h(ME)).json()["file_token"]
    db = main.SessionLocal()
    report = main.PhotoReport(place_name="Cliff Walk", reporter_id=_user(ME)[0],
                              reason="spam", created_at="2026-12-06")
    db.add(report)
    db.flush()
    case_id = report.id
    db.query(main.CaseFile).filter(main.CaseFile.ref == ref).update(
        {main.CaseFile.case_id: case_id})
    db.commit()
    db.close()
    path = f"/api/admin/support/files/{ref}"
    assert client.get(path, headers=_ha(AGENT)).status_code == 403
    assert client.get(path, headers=_ha(RO)).status_code == 403
    r = client.get(path, headers=_ha(SUPER))
    assert r.status_code == 200
    assert r.headers["cache-control"] == "private, no-store"
    client.get(path, headers=_ha(SUPER))      # a second look, the same hour
    db = main.SessionLocal()
    try:
        seen = db.query(main.CaseEvent).filter(
            main.CaseEvent.case_id == case_id,
            main.CaseEvent.event == "evidence_viewed").all()
    finally:
        db.close()
    assert [(e.actor, e.to_value) for e in seen] == [(SUPER, ref)]


def test_any_casework_admin_reads_an_admins_own_attachment():
    ref = _upload(_jpeg(), _ha(AGENT), "/api/admin/support/files").json()[
        "file_token"]
    assert client.get(f"/api/admin/support/files/{ref}",
                      headers=_ha(AGENT)).status_code == 200


def test_a_read_only_admin_cannot_upload():
    r = _upload(_jpeg(), _ha(RO), "/api/admin/support/files")
    assert r.status_code == 403


def test_a_deleted_file_is_gone_for_both_sides():
    ref = _upload(_jpeg(), _h(ME)).json()["file_token"]
    db = main.SessionLocal()
    db.query(main.CaseFile).filter(main.CaseFile.ref == ref).update(
        {main.CaseFile.deleted_at: "2026-12-06T10:00:00"})
    db.commit()
    db.close()
    assert client.get(f"/api/app/support/files/{ref}",
                      headers=_h(ME)).status_code == 404
    assert client.get(f"/api/admin/support/files/{ref}",
                      headers=_ha(SUPER)).status_code == 410


class FakeR2:
    def __init__(self):
        self.objects = {}
        self.puts = []

    def put_object(self, **kw):
        self.puts.append(kw)
        self.objects[kw["Key"]] = kw["Body"]

    def get_object(self, Bucket, Key):
        return {"Body": io.BytesIO(self.objects[Key])}

    def delete_object(self, Bucket, Key):
        self.objects.pop(Key, None)


def test_in_the_bucket_it_is_private_ciphertext(monkeypatch):
    fake = FakeR2()
    monkeypatch.setattr(main, "_USE_R2", True)
    monkeypatch.setattr(main, "_r2_client", lambda: fake)
    monkeypatch.setattr(main, "R2_BUCKET", "test-bucket")
    ref = _upload(_jpeg(), _h(ME)).json()["file_token"]
    [put] = fake.puts
    assert put["Key"].startswith("evidence/")
    assert put["CacheControl"] == "private, no-store"
    assert put["ContentType"] == "application/octet-stream"
    assert not put["Body"].startswith(b"\xff\xd8")
    r = client.get(f"/api/app/support/files/{ref}", headers=_h(ME))
    assert r.status_code == 200 and r.content.startswith(b"\xff\xd8")


# ── deletion knows evidence/ ─────────────────────────────────────────────────

def test_an_evidence_url_is_one_object():
    assert main.media_object_keys("/uploads/evidence/ab-cd.bin") == [
        "evidence/ab-cd.bin"]
    for bad in ("/uploads/evidence/", "/uploads/evidence/../x.jpg",
                "/uploads/evidence/a/b.bin"):
        assert main.media_object_keys(bad) == []


def test_an_evidence_object_is_in_use_until_its_row_is_marked_deleted():
    ref = _upload(_jpeg(), _h(ME)).json()["file_token"]
    key = _row(ref).storage_key
    db = main.SessionLocal()
    try:
        assert main._media_in_use(db, f"/uploads/{key}")
        db.query(main.CaseFile).filter(main.CaseFile.ref == ref).update(
            {main.CaseFile.deleted_at: "2026-12-06T10:00:00"})
        db.flush()
        assert not main._media_in_use(db, f"/uploads/{key}")
    finally:
        db.rollback()
        db.close()


def test_deleting_an_evidence_object_removes_the_private_copy():
    ref = _upload(_jpeg(), _h(ME)).json()["file_token"]
    key = _row(ref).storage_key
    path = main._local_object_path(key)
    assert os.path.exists(path)
    assert "private" in path
    main._delete_object_key(key)
    assert not os.path.exists(path)
