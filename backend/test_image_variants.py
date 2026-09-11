"""Responsive image variants: every upload also stores _md and _th.

Written after a performance pass (2026-09-11) found the app pulling one
~290 KB 1600 px original for every context — including 38 px map pins — and
firing tens of them at once when Explore opened. Photos took minutes and
unrelated API calls queued behind the image traffic.

These tests pin the parts a future change could quietly break: that the
derivatives are actually produced, that they are genuinely smaller, that the
naming convention the CLIENT depends on holds (there is no column storing
these keys — the client derives them), and that deleting an upload takes its
derivatives with it rather than orphaning them in the bucket forever.

Same DB hazard as the other API tests: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import io
import os
import random
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_image_variants.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

# Force LOCAL disk storage. main.py calls load_dotenv(), and backend/.env holds
# real R2 credentials on a developer machine — without this, a test that stores
# an image writes it into the production bucket. Setting the vars here wins
# because load_dotenv() does not override an existing environment variable.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from PIL import Image  # noqa: E402


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── helpers ──────────────────────────────────────────────────────────────────

class _Upload:
    """Minimal stand-in for Starlette's UploadFile (only .file is read)."""

    def __init__(self, raw: bytes):
        self.file = io.BytesIO(raw)


def _photo_bytes(w=2000, h=1400, fmt="JPEG"):
    """A noisy image. A flat colour compresses to almost nothing and would
    make the 'smaller than the original' assertions meaningless."""
    random.seed(7)
    img = Image.new("RGB", (w, h))
    px = img.load()
    for y in range(0, h, 4):
        for x in range(0, w, 4):
            c = (random.randint(0, 255), random.randint(0, 255),
                 random.randint(0, 255))
            for dy in range(4):
                for dx in range(4):
                    px[x + dx, y + dy] = c
    buf = io.BytesIO()
    img.save(buf, fmt, **({"quality": 90} if fmt == "JPEG" else {}))
    return buf.getvalue()


def _path(key):
    return os.path.join("uploads", key)


@pytest.fixture
def stored():
    """Store one upload, hand back its url/name, then clean every file up."""
    url = main.save_upload_image(_Upload(_photo_bytes()))
    name = url.rsplit("/", 1)[1]
    yield url, name
    for key in [name] + [main.variant_key(name, s) for s in main.IMAGE_VARIANTS]:
        try:
            os.remove(_path(key))
        except OSError:
            pass


# ── naming convention (the client derives these keys) ────────────────────────

def test_variant_key_swaps_extension_for_a_webp_suffix():
    assert main.variant_key("abc.jpg", "th") == "abc_th.webp"
    assert main.variant_key("abc.png", "md") == "abc_md.webp"
    # A uuid name with dashes must survive intact — only the extension goes.
    assert main.variant_key("e7-33-98.jpeg", "th") == "e7-33-98_th.webp"


# ── the derivatives exist, and are what they claim to be ─────────────────────

def test_upload_stores_all_three_sizes(stored):
    _, name = stored
    assert os.path.isfile(_path(name)), "the original must still be stored"
    for suffix, (max_px, _q) in main.IMAGE_VARIANTS.items():
        key = main.variant_key(name, suffix)
        assert os.path.isfile(_path(key)), f"missing the {suffix} derivative"
        with Image.open(_path(key)) as img:
            assert img.format == "WEBP", f"{suffix} should be WebP"
            assert max(img.size) <= max_px, \
                f"{suffix} long edge {max(img.size)} exceeds {max_px}"


def test_thumbnail_is_dramatically_smaller_than_the_original(stored):
    _, name = stored
    original = os.path.getsize(_path(name))
    thumb = os.path.getsize(_path(main.variant_key(name, "th")))
    medium = os.path.getsize(_path(main.variant_key(name, "md")))
    assert thumb < medium < original, "each step down must actually be smaller"
    # The whole point is that a map pin stops paying for a full-size photo.
    assert thumb * 5 < original, \
        f"thumbnail {thumb}B is not meaningfully smaller than {original}B"


def test_original_is_still_capped_at_1600(stored):
    _, name = stored
    with Image.open(_path(name)) as img:
        assert max(img.size) <= 1600


# ── deleting an upload must not orphan its derivatives ───────────────────────

def test_delete_upload_removes_the_derivatives_too():
    url = main.save_upload_image(_Upload(_photo_bytes()))
    name = url.rsplit("/", 1)[1]
    keys = [name] + [main.variant_key(name, s) for s in main.IMAGE_VARIANTS]
    assert all(os.path.isfile(_path(k)) for k in keys)

    main.delete_upload(url)

    left = [k for k in keys if os.path.isfile(_path(k))]
    assert not left, f"these were orphaned in storage: {left}"


def test_delete_upload_still_ignores_external_urls():
    # OAuth avatars and the picsum fallback are not ours to delete.
    main.delete_upload("https://lh3.googleusercontent.com/a/abc123")
    main.delete_upload(None)
    main.delete_upload("")


# ── animation is preserved, so GIFs get no resized derivatives ───────────────

def test_gif_keeps_its_animation_and_gets_no_derivatives():
    frames = [Image.new("RGB", (60, 40), (i * 60, 0, 0)) for i in range(3)]
    buf = io.BytesIO()
    frames[0].save(buf, "GIF", save_all=True, append_images=frames[1:], duration=80)
    url = main.save_upload_image(_Upload(buf.getvalue()))
    name = url.rsplit("/", 1)[1]
    try:
        assert name.endswith(".gif")
        for suffix in main.IMAGE_VARIANTS:
            assert not os.path.isfile(_path(main.variant_key(name, suffix))), \
                "resizing a GIF would flatten it to one frame"
    finally:
        main.delete_upload(url)
