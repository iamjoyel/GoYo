"""An upload is judged from its bytes before any decoder touches it.

Security audit 2026-10-31, finding 10. The Connect photo route read the whole upload
into memory with no limit, then handed those unvalidated bytes to OpenCV (which will
decode BMP, TIFF and a dozen other formats nobody offered it) before the magic-byte
check in save_upload_image ever ran. And the only guard against a decompression bomb
was Pillow's own, which merely WARNS between 89 and 179 million pixels: a 144 MP
image was decoded in full, 700 MB or so, on a one-gigabyte single-worker box.

Now the size is capped at read time, the type is checked from the bytes before the
person detector sees them, and a picture whose header claims more than
MAX_UPLOAD_PIXELS (25 MP) is refused without a pixel being decoded. The cap is far
above anything the app sends (the cropper's output is at most 1200 x 1600) and above
any photo that fits the 8 MB limit anyway.

Header-only PNG and GIF files stand in for the bombs: a few dozen bytes that CLAIM
to be huge, which is all the check needs and all an attacker has to send.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import io
import os
import struct
import sys
import types
import zlib

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_upload_limits.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
# main.py calls load_dotenv(); on a developer machine backend/.env holds live R2 keys,
# and these tests store files. Local disk only.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi import HTTPException  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from PIL import Image  # noqa: E402
from starlette.requests import Request  # noqa: E402

client = TestClient(main.app)

OWNER = "photographer@example.com"
# Looked up by name so the file still loads, and fails on behaviour, before the cap exists.
MAX_PIXELS = getattr(main, "MAX_UPLOAD_PIXELS", 25_000_000)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# -- helpers -------------------------------------------------------------------

class _Upload:
    """Minimal stand-in for Starlette's UploadFile (only .file is read)."""

    def __init__(self, raw: bytes):
        self.file = io.BytesIO(raw)


def _png_claiming(width, height):
    """A PNG whose header says width x height and which holds 16 bytes of pixels."""
    def chunk(tag, body):
        c = tag + body
        return (struct.pack(">I", len(body)) + c
                + struct.pack(">I", zlib.crc32(c) & 0xFFFFFFFF))
    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(b"\x00" * 16))
            + chunk(b"IEND", b""))


def _gif_claiming(width, height):
    """A GIF whose screen is width x height and whose one frame is a single pixel."""
    return (b"GIF89a" + struct.pack("<HHBBB", width, height, 0x80, 0, 0)
            + b"\x00\x00\x00\xff\xff\xff"
            + b"\x2c" + struct.pack("<HHHHB", 0, 0, 1, 1, 0)
            + b"\x02\x02\x44\x01\x00" + b";")


def _photo(width=1200, height=1600, fmt="JPEG"):
    buf = io.BytesIO()
    Image.new("RGB", (width, height), (200, 120, 90)).save(buf, fmt)
    return buf.getvalue()


def _auth(email):
    return {"Authorization": f"Bearer {main.create_session_token(email)}"}


def _request(email):
    """A request carrying `email`'s session token, for calling the route directly."""
    token = main.create_session_token(email)
    return Request({"type": "http", "method": "POST", "path": "/", "query_string": b"",
                    "headers": [(b"authorization", f"Bearer {token}".encode())],
                    "client": ("203.0.113.9", 4000), "server": ("testserver", 80),
                    "scheme": "http"})


def _profile(email):
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name="photographer", email=email, password="x",
                         role="User", status="Active", joined="2026-01-01",
                         first_name="Pat"))
        db.commit()
        db.add(main.ConnectProfile(user_email=email, display_name="Pat", age=30,
                                   gender="female", home_lat=55.95, home_lon=-3.19,
                                   discoverable=True, shadowbanned=False,
                                   created_at=main._now_str()))
        db.commit()
    finally:
        db.close()


def _upload(category, raw, name="photo.jpg", mime="image/jpeg", email=OWNER):
    return client.post(f"/api/connect/profile/{email}/image",
                       params={"category": category},
                       files={"file": (name, raw, mime)}, headers=_auth(email))


def _hash_rows():
    db = main.SessionLocal()
    try:
        return db.query(main.ConnectImageHash).count()
    finally:
        db.close()


class _Detector:
    """Stands in for image_has_person and records what it was asked to look at, so a
    test can say the detector never saw a file, and no hostile bytes reach OpenCV."""

    def __init__(self):
        self.calls = []

    def __call__(self, data):
        self.calls.append(data)
        return True


@pytest.fixture
def detector(monkeypatch):
    spy = _Detector()
    monkeypatch.setattr(main, "image_has_person", spy)
    return spy


def _uploads_dir():
    try:
        return set(os.listdir("uploads"))
    except FileNotFoundError:
        return set()


def _wipe():
    db = main.SessionLocal()
    for model in (main.ConnectImageHash, main.ConnectProfile, main.User):
        db.query(model).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    before = _uploads_dir()
    yield
    _wipe()          # the CI run shares one database across files: leave no rows behind
    for name in _uploads_dir() - before:          # whatever the test stored
        try:
            os.remove(os.path.join("uploads", name))
        except OSError:
            pass


@pytest.fixture
def stored_names():
    """Names of the files a test left in uploads/, for 'nothing was stored'."""
    before = _uploads_dir()
    return lambda: sorted(_uploads_dir() - before)


# -- the size is capped when the bytes are read --------------------------------

def test_the_route_never_reads_more_than_the_cap_plus_one():
    _profile(OWNER)

    class _ReadSpy:
        def __init__(self, payload):
            self.reads = []
            self._buf = io.BytesIO(payload)

        def read(self, n=-1):
            self.reads.append(n)
            return self._buf.read(n)

        def seek(self, *args):
            return self._buf.seek(*args)

    spy = _ReadSpy(b"\x89PNG\r\n\x1a\n" + b"\0" * (main.MAX_UPLOAD_BYTES + 100))
    db = main.SessionLocal()
    try:
        with pytest.raises(HTTPException) as refused:
            main.upload_connect_image(OWNER, "profile", _request(OWNER),
                                      file=types.SimpleNamespace(file=spy), db=db)
    finally:
        db.close()
    assert refused.value.status_code == 400
    assert spy.reads, "the route read nothing?"
    assert all(0 < n <= main.MAX_UPLOAD_BYTES + 1 for n in spy.reads), (
        f"an unbounded read took the whole body into memory: {spy.reads}")


def test_a_body_over_the_cap_is_refused_before_the_detector_sees_it(detector):
    _profile(OWNER)
    raw = b"\x89PNG\r\n\x1a\n" + b"\0" * (main.MAX_UPLOAD_BYTES + 1 - 8)
    r = _upload("main", raw, "big.png", "image/png")
    assert r.status_code == 400, r.text
    assert "8 MB" in r.text
    assert detector.calls == []


# -- the type is checked before OpenCV, which decodes far more than we allow ---

@pytest.mark.parametrize("junk", [
    b"this is not an image at all " * 40,
    b"MZ\x90\x00" + b"\0" * 400,
])
def test_a_non_image_is_refused_before_the_detector_sees_it(detector, junk):
    _profile(OWNER)
    r = _upload("main", junk)
    assert r.status_code == 400, r.text
    assert detector.calls == []


@pytest.mark.parametrize("fmt", ["BMP", "TIFF"])
def test_a_format_opencv_decodes_but_we_do_not_allow_is_refused_first(detector, fmt):
    _profile(OWNER)
    r = _upload("main", _photo(64, 64, fmt), f"photo.{fmt.lower()}", "image/x")
    assert r.status_code == 400, r.text
    assert "JPEG, PNG, GIF or WebP" in r.text
    assert detector.calls == []


def test_a_file_with_an_image_signature_and_no_readable_header_is_refused():
    # Magic bytes alone prove nothing. A header Pillow cannot read is a size we cannot
    # check, and what we cannot size we cannot allow -- it used to be stored as sent.
    junk = b"\x89PNG\r\n\x1a\n" + b"garbage" * 20
    with pytest.raises(HTTPException) as refused:
        main.save_upload_image(_Upload(junk))
    assert refused.value.status_code == 400
    assert "not a valid image" in refused.value.detail


# -- a picture is refused on what its header claims ----------------------------

def test_a_pixel_bomb_is_refused_before_anything_decodes_it(detector, stored_names):
    _profile(OWNER)
    r = _upload("main", _png_claiming(30000, 30000), "bomb.png", "image/png")
    assert r.status_code == 400, r.text
    assert "megapixels" in r.text
    assert detector.calls == []
    assert stored_names() == []
    assert _hash_rows() == 0


@pytest.mark.filterwarnings("ignore::PIL.Image.DecompressionBombWarning")
def test_an_image_pillow_only_warns_about_is_still_refused(detector):
    # 90 MP: past Pillow's limit, short of twice it, so Pillow opens it with a
    # warning and the old code decoded all of it.
    _profile(OWNER)
    r = _upload("main", _png_claiming(10000, 9000), "huge.png", "image/png")
    assert r.status_code == 400, r.text
    assert detector.calls == []


def test_the_pixel_cap_is_exactly_the_cap():
    # At the validator, because a header-only file has no pixels to write again, and a
    # picture whose pixels cannot be read is refused by save_upload_image (finding 20).
    width = 5000
    assert main._check_image_bytes(_png_claiming(width, MAX_PIXELS // width)) == "png"
    with pytest.raises(HTTPException) as refused:
        main._check_image_bytes(_png_claiming(width, MAX_PIXELS // width + 1))
    assert refused.value.status_code == 400
    assert "megapixels" in refused.value.detail


def test_a_gif_with_an_enormous_canvas_is_refused(stored_names):
    # The header check refuses it before animated_images decodes a single frame, so a
    # 4-gigapixel canvas never reaches the decoder (or a phone that displays it).
    with pytest.raises(HTTPException) as refused:
        main.save_upload_image(_Upload(_gif_claiming(65535, 65535)))
    assert refused.value.status_code == 400
    assert stored_names() == []


def test_an_ordinary_gif_is_still_accepted(stored_names):
    url = main.save_upload_image(_Upload(_gif_claiming(120, 90)))
    assert url.startswith("/uploads/") and url.endswith(".gif")


# -- and what the app really sends still goes through --------------------------

def test_a_main_photo_still_uploads_and_the_detector_still_looks_at_it(detector):
    _profile(OWNER)
    raw = _photo(1200, 1600)                       # the cropper's largest output
    r = _upload("main", raw)
    assert r.status_code == 200, r.text
    assert r.json()["category"] == "main"
    assert detector.calls == [raw]                 # once, on the original bytes
    assert os.path.exists(os.path.join("uploads", r.json()["url"].rsplit("/", 1)[1]))


def test_a_profile_photo_uploads_without_the_detector(detector):
    _profile(OWNER)
    r = _upload("profile", _photo(1080, 1080))
    assert r.status_code == 200, r.text
    assert detector.calls == []


def test_a_photo_at_a_phones_usual_size_is_not_refused(detector):
    _profile(OWNER)
    # 12 MP, 4000 x 3000: every phone's default output.
    r = _upload("traveler", _photo(4000, 3000, "JPEG"))
    assert r.status_code == 200, r.text


def test_the_real_detector_still_judges_a_validated_main_photo(stored_names):
    # No stand-in here: the validated bytes really reach OpenCV, which finds nobody in
    # a flat colour, so the traveller gets the usual message and nothing is stored.
    _profile(OWNER)
    r = _upload("main", _photo(1200, 1600))
    assert r.status_code == 400, r.text
    assert "find a person" in r.text
    assert stored_names() == []


def _encoded(fmt, mode="RGB", **save):
    buf = io.BytesIO()
    fill = (120, 60, 30) if mode in ("RGB", "RGBA", "CMYK") else 0
    Image.new(mode, (64, 48), fill).save(buf, fmt, **save)
    return buf.getvalue()


@pytest.mark.parametrize("name,make", [
    ("jpeg", lambda: _encoded("JPEG")),
    ("jpeg-progressive", lambda: _encoded("JPEG", progressive=True)),
    ("jpeg-cmyk", lambda: _encoded("JPEG", "CMYK")),
    ("png-rgba", lambda: _encoded("PNG", "RGBA")),
    ("png-palette", lambda: _encoded("PNG", "P")),
    ("png-grey", lambda: _encoded("PNG", "L")),
    ("webp-lossy", lambda: _encoded("WEBP", quality=80)),
    ("webp-lossless", lambda: _encoded("WEBP", lossless=True)),
    ("gif", lambda: _encoded("GIF", "P")),
])
def test_every_ordinary_format_still_passes_the_check(name, make):
    # Refusing a header Pillow cannot read is only safe if Pillow reads every picture
    # a phone or a browser really produces.
    assert main._check_image_bytes(make()) in ("jpg", "png", "gif", "webp")


# -- the duplicate-photo hash --------------------------------------------------
# upload_connect_image compares a perceptual hash of every Connect photo with every other
# account's, to catch somebody reusing another traveller's pictures. _dhash_image swallows
# every exception and answers None, so a library change that broke it would switch the check
# off without a sound. Pillow 13 deprecates Image.getdata (removed in Pillow 14, due
# 2027-10-15); these values were taken before the switch to get_flattened_data and pin the
# answer across it.

def _smooth_picture(width=200, height=150):
    from PIL import ImageDraw
    img = Image.new("RGB", (width, height))
    px = img.load()
    for y in range(height):
        for x in range(width):
            px[x, y] = (int(255 * x / width), int(255 * y / height), 128)
    draw = ImageDraw.Draw(img)
    draw.rectangle([width // 4, height // 4, width // 2, height // 2], fill=(250, 250, 20))
    draw.ellipse([width // 2, height // 2, width - 10, height - 10], fill=(10, 10, 200))
    return img


def _picture_bytes(img, fmt, **save):
    buf = io.BytesIO()
    img.save(buf, fmt, **save)
    return buf.getvalue()


_PICTURE_HASH = "000018181c1a1c0c"


def test_the_duplicate_photo_hash_is_the_one_it_always_was():
    assert main._dhash_image(_picture_bytes(_smooth_picture(), "PNG")) == _PICTURE_HASH


def test_the_hash_survives_resizing_and_recompression():
    pic = _smooth_picture()
    for raw in (_picture_bytes(pic.resize((400, 300)), "PNG"),
                _picture_bytes(pic, "JPEG", quality=80),
                _picture_bytes(pic, "WEBP", quality=80)):
        assert main._dhash_image(raw) == _PICTURE_HASH


def test_a_different_picture_hashes_differently():
    flipped = _smooth_picture().transpose(Image.FLIP_LEFT_RIGHT)
    assert main._dhash_image(_picture_bytes(flipped, "PNG")) == "ffffe7e7c7a7c7cf"


def test_something_that_is_not_a_picture_has_no_hash():
    assert main._dhash_image(b"not an image") is None
