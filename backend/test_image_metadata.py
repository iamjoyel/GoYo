"""A stored photo carries pixels and nothing else: no GPS, no camera, no author.

Security audit 2026-10-31, finding 20. An image of 1600 px or less was stored byte for byte
as it arrived, so whatever the phone (or the cropper, which copies the GPS tags into its
JPEG) left in it was published with it: the latitude and longitude of a selfie, the camera
model, the time. Every JPEG, PNG and WebP is now decoded and written again, which leaves
the metadata behind. The camera's rotation is applied to the pixels first, because the
rotation lives in the metadata and a browser would otherwise show the picture on its side.
The colour profile is kept: it says how to show the colours and holds no location.

GIFs are stored as sent (an animated one cannot be redrawn from one frame), and so is an
animated WebP. A picture whose pixels cannot be read is refused: storing the original would
store its metadata.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import io
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_image_metadata.db")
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
from PIL import Image, ImageCms  # noqa: E402
from PIL.PngImagePlugin import PngInfo  # noqa: E402

SECRET = "SecretCameraMake"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# -- helpers -------------------------------------------------------------------

class _Upload:
    def __init__(self, raw):
        self.file = io.BytesIO(raw)


def _uploads_dir():
    try:
        return set(os.listdir("uploads"))
    except FileNotFoundError:
        return set()


@pytest.fixture(autouse=True)
def _clean_uploads():
    before = _uploads_dir()
    yield
    for name in _uploads_dir() - before:
        try:
            os.remove(os.path.join("uploads", name))
        except OSError:
            pass


def _exif(orientation=None):
    exif = Image.Exif()
    exif[0x010F] = SECRET                    # Make
    exif[0x0110] = "SecretCameraModel"       # Model
    if orientation:
        exif[0x0112] = orientation
    exif[0x8825] = {1: "N", 2: (51.0, 30.0, 26.0), 3: "W", 4: (0.0, 7.0, 34.0)}
    return exif


def _picture(width=600, height=400):
    """Left half red, right half blue, so a rotation is visible in the pixels."""
    img = Image.new("RGB", (width, height), (0, 0, 255))
    img.paste((255, 0, 0), (0, 0, width // 2, height))
    return img


def _jpeg(width=600, height=400, orientation=None, icc=None):
    buf = io.BytesIO()
    kwargs = {"exif": _exif(orientation).tobytes()}
    if icc:
        kwargs["icc_profile"] = icc
    _picture(width, height).save(buf, "JPEG", quality=90, **kwargs)
    raw = buf.getvalue()
    # The test is only worth anything if the file really carries what it should lose.
    assert b"Exif\x00\x00" in raw and SECRET.encode() in raw
    return raw


def _store(raw):
    url = main.save_upload_image(_Upload(raw))
    name = url.rsplit("/", 1)[1]
    with open(os.path.join("uploads", name), "rb") as f:
        return name, f.read()


def _variants(name):
    out = {}
    for suffix in main.IMAGE_VARIANTS:
        path = os.path.join("uploads", main.variant_key(name, suffix))
        with open(path, "rb") as f:
            out[suffix] = f.read()
    return out


def _carries_no_metadata(raw):
    img = Image.open(io.BytesIO(raw))
    assert len(img.getexif()) == 0, dict(img.getexif())
    assert not img.getexif().get_ifd(0x8825), "GPS survived"
    for key in ("exif", "xmp", "comment", "Location", "Comment", "Author"):
        assert key not in img.info, key
    for needle in (SECRET.encode(), b"SecretCameraModel", b"SecretNote",
                   b"Exif\x00\x00", b"eXIf", b"EXIF", b"XMP ", b"tEXt", b"iTXt"):
        assert needle not in raw, needle


# -- JPEG ----------------------------------------------------------------------

def test_a_small_jpeg_is_stored_without_its_gps_and_camera_tags():
    _, stored = _store(_jpeg())
    _carries_no_metadata(stored)


def test_a_large_jpeg_is_still_stripped_as_it_always_was():
    _, stored = _store(_jpeg(2400, 1600))
    _carries_no_metadata(stored)
    assert max(Image.open(io.BytesIO(stored)).size) <= 1600


def test_the_derivatives_carry_no_metadata_either():
    name, _ = _store(_jpeg())
    for raw in _variants(name).values():
        _carries_no_metadata(raw)


def test_the_cameras_rotation_is_applied_to_the_pixels_before_it_is_dropped():
    # Orientation 6: the sensor's top is on the viewer's right, so the file must be shown
    # turned a quarter clockwise. A browser does that from the tag; with the tag gone the
    # pixels have to carry it, or the picture lands on its side.
    _, stored = _store(_jpeg(600, 400, orientation=6))
    img = Image.open(io.BytesIO(stored))
    assert img.size == (400, 600)
    assert img.getexif().get(0x0112) in (None, 1)
    top, bottom = img.getpixel((200, 20)), img.getpixel((200, 580))
    assert top[0] > 200 and top[2] < 60, "the red half should now be on top"
    assert bottom[2] > 200 and bottom[0] < 60, "and the blue half underneath"


def test_an_upright_photo_keeps_its_size_and_looks_the_same():
    _, stored = _store(_jpeg(600, 400))
    img = Image.open(io.BytesIO(stored))
    assert img.size == (600, 400)
    left, right = img.getpixel((100, 200)), img.getpixel((500, 200))
    assert left[0] > 200 and right[2] > 200


def test_the_colour_profile_is_kept_because_it_holds_no_location():
    profile = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
    _, stored = _store(_jpeg(icc=profile))
    img = Image.open(io.BytesIO(stored))
    assert img.info.get("icc_profile"), "colours would shift on a wide-gamut phone"
    _carries_no_metadata(stored)


# -- PNG and WebP --------------------------------------------------------------

def test_a_png_loses_its_exif_chunk_and_its_text():
    info = PngInfo()
    info.add_text("Comment", "SecretNote: taken at home")
    info.add_text("Location", "51.5,-0.12")
    buf = io.BytesIO()
    _picture().save(buf, "PNG", exif=_exif().tobytes(), pnginfo=info)
    raw = buf.getvalue()
    assert b"eXIf" in raw and b"SecretNote" in raw
    _, stored = _store(raw)
    _carries_no_metadata(stored)


def test_the_rotation_is_applied_to_a_png_and_a_webp_too():
    # One code path for all three, but only the JPEG was ever shown to turn.
    for fmt in ("PNG", "WEBP"):
        buf = io.BytesIO()
        _picture(600, 400).save(buf, fmt, exif=_exif(orientation=6).tobytes())
        _, stored = _store(buf.getvalue())
        img = Image.open(io.BytesIO(stored))
        assert img.size == (400, 600), fmt
        assert img.getexif().get(0x0112) in (None, 1), fmt
        assert img.getpixel((200, 20))[0] > 200, f"{fmt}: the red half should be on top"


def test_a_webp_loses_its_exif_and_xmp():
    buf = io.BytesIO()
    _picture().save(buf, "WEBP", exif=_exif().tobytes(),
                    xmp=b"<x:xmpmeta>SecretNote</x:xmpmeta>")
    raw = buf.getvalue()
    assert b"EXIF" in raw and b"XMP " in raw
    _, stored = _store(raw)
    _carries_no_metadata(stored)


# -- what is left alone ----------------------------------------------------------

def test_a_gif_is_stored_as_sent_and_keeps_its_animation():
    # Different colours: Pillow folds identical consecutive frames into one.
    frames = [Image.new("RGB", (40, 30), c)
              for c in ((255, 0, 0), (0, 255, 0), (0, 0, 255))]
    buf = io.BytesIO()
    frames[0].save(buf, "GIF", save_all=True, append_images=frames[1:], duration=80)
    raw = buf.getvalue()
    assert Image.open(io.BytesIO(raw)).n_frames == 3
    _, stored = _store(raw)
    assert stored == raw
    assert Image.open(io.BytesIO(stored)).n_frames == 3


def test_an_animated_webp_keeps_its_animation():
    frames = [Image.new("RGB", (40, 30), c) for c in ((255, 0, 0), (0, 255, 0))]
    buf = io.BytesIO()
    frames[0].save(buf, "WEBP", save_all=True, append_images=frames[1:], duration=80)
    name, stored = _store(buf.getvalue())
    assert getattr(Image.open(io.BytesIO(stored)), "n_frames", 1) == 2
    assert os.path.exists(os.path.join("uploads", main.variant_key(name, "md")))


# -- a picture whose pixels cannot be read --------------------------------------

def test_a_picture_with_unreadable_pixels_is_refused_not_stored_with_its_tags():
    raw = _jpeg()
    cut = raw[: int(len(raw) * 0.6)]               # header and EXIF intact, data cut off
    before = _uploads_dir()
    with pytest.raises(HTTPException) as refused:
        main.save_upload_image(_Upload(cut))
    assert refused.value.status_code == 400
    assert "not a valid image" in refused.value.detail
    assert _uploads_dir() == before, "nothing may be stored"
