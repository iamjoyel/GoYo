"""A stored photo carries pixels and nothing else: no GPS, no camera, no author.

Security audit 2026-10-31, finding 20. An image of 1600 px or less was stored byte for byte
as it arrived, so whatever the phone (or the cropper, which copies the GPS tags into its
JPEG) left in it was published with it: the latitude and longitude of a selfie, the camera
model, the time. Every JPEG, PNG and WebP is now decoded and written again, which leaves
the metadata behind. The camera's rotation is applied to the pixels first, because the
rotation lives in the metadata and a browser would otherwise show the picture on its side.
The colour profile is kept: it says how to show the colours and holds no location.

An animation is written again too (owner report, 2026-11-20): GIFs and animated WebP and PNG
were stored byte for byte, so an animated WebP kept its EXIF GPS block. Every frame is now
rebuilt from its pixels and written with only its timing, the loop count and transparency
(animated_images.py); the tests below check both that it still plays the same and that the
GPS, EXIF, XMP and comments are gone. A picture whose pixels cannot be read is refused:
storing the original would store its metadata.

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
import animated_images  # noqa: E402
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


# -- animations: still animated, and nothing else -------------------------------
#
# Owner report, 2026-11-20: GIFs and animated WebP were stored as sent, so an animated WebP
# with GPS EXIF published it to anyone who downloaded the original. Each fixture below
# carries GPS EXIF (or, in a GIF, GPS written into XMP, the only place a GIF can hold it),
# XMP and a comment, and each test checks the stored file both ways: the animation plays
# as before, and none of that is left.

GPS_XMP = (b'<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF><rdf:Description '
           b'exif:GPSLatitude="51,30.26N" exif:GPSLongitude="0,7.34W">SecretNote'
           b'</rdf:Description></rdf:RDF></x:xmpmeta>')
DURATIONS = [80, 120, 200]
COLOURS = ((255, 0, 0), (0, 255, 0), (0, 0, 255))


def _frames(alpha, size=(40, 30)):
    """Three frames in different colours (writers fold identical neighbours into one).
    With alpha, each frame has a transparent band in a different place, so a pixel that
    was opaque in one frame turns transparent in the next."""
    out = []
    for i, colour in enumerate(COLOURS):
        frame = Image.new("RGBA", size, colour + (255,))
        if alpha:
            frame.paste((0, 0, 0, 0), (i * 10, 0, i * 10 + 10, size[1]))
        out.append(frame if alpha else frame.convert("RGB"))
    return out


def _gif_with_xmp_and_comment(raw):
    """`raw` with an XMP application extension holding GPS text inserted before the
    first frame. Pillow has no writer for one, so it is put in by hand."""
    flags = raw[10]
    table = 3 * (2 ** ((flags & 7) + 1)) if flags & 0x80 else 0
    at = 13 + table
    payload = GPS_XMP + bytes(range(255, -1, -1))     # the "magic trailer" XMP ends with
    blocks = b"".join(bytes([len(payload[i:i + 255])]) + payload[i:i + 255]
                      for i in range(0, len(payload), 255))
    return raw[:at] + b"\x21\xff\x0bXMP DataXMP" + blocks + b"\x00" + raw[at:]


def _animated(kind, alpha=False, loop=3, frames=None, durations=None):
    frames = frames or _frames(alpha)
    durations = durations or DURATIONS[:len(frames)]
    buf = io.BytesIO()
    options = {"save_all": True, "append_images": frames[1:], "duration": durations}
    if loop is not None:
        options["loop"] = loop
    if kind == "gif":
        frames[0].save(buf, "GIF", comment=b"SecretNote: taken at home",
                       disposal=2, **options)
        raw = _gif_with_xmp_and_comment(buf.getvalue())
        assert b"XMP DataXMP" in raw and b"SecretNote" in raw and b"GPSLatitude" in raw
        # Pillow parses the comment but keeps no XMP for a GIF, so the bytes are the check.
        assert "comment" in Image.open(io.BytesIO(raw)).info
        return raw
    profile = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
    if kind == "webp":
        frames[0].save(buf, "WEBP", exif=_exif().tobytes(), xmp=GPS_XMP,
                       icc_profile=profile, lossless=True, **options)
        raw = buf.getvalue()
        assert b"EXIF" in raw and b"XMP " in raw and b"ICCP" in raw
    else:
        info = PngInfo()
        info.add_text("Comment", "SecretNote: taken at home")
        info.add_itxt("XML:com.adobe.xmp", GPS_XMP.decode())
        frames[0].save(buf, "PNG", exif=_exif().tobytes(), pnginfo=info, **options)
        raw = buf.getvalue()
        assert b"eXIf" in raw and b"tEXt" in raw and b"iTXt" in raw
    assert SECRET.encode() in raw
    return raw


def _playback(raw):
    """What a viewer sees: each frame's composited RGBA pixels and duration, and the loop."""
    img = Image.open(io.BytesIO(raw))
    shown = []
    for index in range(getattr(img, "n_frames", 1)):
        img.seek(index)
        img.load()
        shown.append((img.convert("RGBA").tobytes(), int(img.info.get("duration") or 0)))
    return img.format, shown, img.info.get("loop")


def _carries_no_animation_metadata(raw):
    _carries_no_metadata(raw)
    img = Image.open(io.BytesIO(raw))
    for key in ("icc_profile", "XML:com.adobe.xmp"):
        assert key not in img.info, key
    for needle in (b"GPS", b"XMP Data", b"xmpmeta", b"ICCP", b"iCCP", b"taken at home"):
        assert needle not in raw, needle


@pytest.mark.parametrize("kind", ["gif", "webp", "png"])
@pytest.mark.parametrize("alpha", [False, True], ids=["opaque", "transparent"])
def test_an_animation_plays_the_same_and_loses_its_gps_exif_xmp_and_comment(kind, alpha):
    raw = _animated(kind, alpha=alpha)
    name, stored = _store(raw)
    assert name.endswith("." + kind)
    assert stored != raw
    _carries_no_animation_metadata(stored)
    before, after = _playback(raw), _playback(stored)
    assert after[0] == before[0], "same format"
    assert len(after[1]) == len(before[1]) == 3, "every frame kept"
    assert [d for _, d in after[1]] == DURATIONS, "every frame's timing kept"
    assert after[2] == before[2] == 3, "the loop count kept"
    for index, ((was, _), (now, _)) in enumerate(zip(before[1], after[1])):
        assert now == was, f"frame {index} looks different (colour or transparency)"


def test_a_gif_that_plays_once_still_plays_once():
    # No NETSCAPE extension means "play once"; writing loop=0 would make it loop forever.
    raw = _animated("gif", loop=None)
    assert "loop" not in Image.open(io.BytesIO(raw)).info
    _, stored = _store(raw)
    assert "loop" not in Image.open(io.BytesIO(stored)).info
    _carries_no_animation_metadata(stored)


def test_a_gif_that_loops_forever_still_does():
    _, stored = _store(_animated("gif", loop=0))
    assert Image.open(io.BytesIO(stored)).info.get("loop") == 0


def test_a_still_gif_loses_its_comment_too():
    buf = io.BytesIO()
    Image.new("RGB", (40, 30), (255, 0, 0)).save(buf, "GIF", comment=b"SecretNote")
    raw = _gif_with_xmp_and_comment(buf.getvalue())
    name, stored = _store(raw)
    assert name.endswith(".gif")
    _carries_no_animation_metadata(stored)
    assert Image.open(io.BytesIO(stored)).convert("RGB").getpixel((5, 5)) == (255, 0, 0)


def test_gifs_still_get_no_derivatives_and_animated_webp_still_does():
    gif, _ = _store(_animated("gif"))
    for suffix in main.IMAGE_VARIANTS:
        assert not os.path.exists(os.path.join("uploads", main.variant_key(gif, suffix)))
    webp, _ = _store(_animated("webp"))
    for raw in _variants(webp).values():
        _carries_no_animation_metadata(raw)


# -- animations the sanitizer will not take ---------------------------------------

def _refused(raw):
    before = _uploads_dir()
    with pytest.raises(HTTPException) as refused:
        main.save_upload_image(_Upload(raw))
    assert refused.value.status_code == 400
    assert _uploads_dir() == before, "nothing may be stored, least of all the original"
    return refused.value.detail


def _tiny_frames(count):
    # Alternate two colours so no writer folds neighbouring frames together.
    return [Image.new("RGB", (2, 2), COLOURS[i % 2]) for i in range(count)]


@pytest.mark.parametrize("kind", ["gif", "webp", "png"])
def test_an_animation_with_too_many_frames_is_refused(kind):
    limit = animated_images.MAX_ANIMATION_FRAMES
    raw = _animated(kind, frames=_tiny_frames(limit + 1), durations=[20] * (limit + 1))
    assert "frames" in _refused(raw)


@pytest.mark.parametrize("kind", ["gif", "webp", "png"])
def test_an_animation_at_the_frame_limit_is_accepted(kind):
    limit = animated_images.MAX_ANIMATION_FRAMES
    raw = _animated(kind, frames=_tiny_frames(limit), durations=[20] * limit)
    _, stored = _store(raw)
    assert Image.open(io.BytesIO(stored)).n_frames == limit


@pytest.mark.parametrize("kind", ["gif", "webp", "png"])
def test_an_animation_over_the_decoded_pixel_budget_is_refused(kind, monkeypatch):
    # Three 40 x 30 frames are 3,600 decoded pixels; a budget of 2,400 lets two through.
    monkeypatch.setattr(animated_images, "MAX_ANIMATION_PIXELS", 2 * 40 * 30)
    assert "too large" in _refused(_animated(kind))


def test_a_gif_is_refused_before_the_frame_that_breaks_the_budget_is_decoded(monkeypatch):
    # A GIF states no frame count, so the budget is checked frame by frame. The frame
    # that would break it must never be decoded: that is the cost being bounded.
    monkeypatch.setattr(animated_images, "MAX_ANIMATION_PIXELS", 2 * 40 * 30)
    loaded = []
    real_load = Image.Image.load

    def counting_load(self):
        if getattr(self, "format", None) == "GIF":
            loaded.append(self.tell())
        return real_load(self)

    monkeypatch.setattr(Image.Image, "load", counting_load)
    _refused(_animated("gif"))
    assert 2 not in loaded, loaded


def test_the_limits_are_the_documented_ones():
    assert animated_images.MAX_ANIMATION_FRAMES == 300
    assert animated_images.MAX_ANIMATION_PIXELS == main.MAX_UPLOAD_PIXELS == 25_000_000


@pytest.mark.parametrize("kind", ["gif", "webp", "png"])
def test_a_truncated_animation_is_refused_not_stored_as_sent(kind):
    raw = _animated(kind, frames=_frames(False, size=(120, 90)))
    assert "not a valid image" in _refused(raw[: int(len(raw) * 0.7)])


def test_an_animation_in_an_odd_colour_mode_is_refused():
    frames = [Image.new("I;16", (20, 10), v) for v in (100, 30000)]
    buf = io.BytesIO()
    frames[0].save(buf, "PNG", save_all=True, append_images=frames[1:], duration=50)
    assert Image.open(io.BytesIO(buf.getvalue())).mode == "I;16"
    assert "colour format" in _refused(buf.getvalue())


def test_a_still_webp_and_png_are_still_written_as_stills():
    # The animation path is for animations: a still keeps its colour profile (as above)
    # and is size-capped, which the animation writer does not do.
    for fmt in ("PNG", "WEBP"):
        buf = io.BytesIO()
        _picture(2400, 1600).save(buf, fmt)
        _, stored = _store(buf.getvalue())
        img = Image.open(io.BytesIO(stored))
        assert not getattr(img, "is_animated", False), fmt
        assert max(img.size) == 1600, fmt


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
