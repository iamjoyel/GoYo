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

def test_releasing_an_upload_removes_the_derivatives_too():
    url = main.save_upload_image(_Upload(_photo_bytes()))
    name = url.rsplit("/", 1)[1]
    keys = [name] + [main.variant_key(name, s) for s in main.IMAGE_VARIANTS]
    assert all(os.path.isfile(_path(k)) for k in keys)

    main.release_upload(url)

    left = [k for k in keys if os.path.isfile(_path(k))]
    assert not left, f"these were orphaned in storage: {left}"


def test_releasing_still_ignores_external_urls():
    # OAuth avatars and the picsum fallback are not ours to delete.
    main.release_upload("https://lh3.googleusercontent.com/a/abc123")
    main.release_upload(None)
    main.release_upload("")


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
        main.release_upload(url)


# ── an upload two rows share is not one owner's to delete ────────────────────
#
# A highlight picked from a spot stores the spot's own /uploads/ path (the
# server copies it in _apply_highlight_place, the dashboard in its form). Every
# content-admin edit used to call delete_upload() on the path it let go of, so
# removing a highlight deleted the spot's photo from the bucket while the spot
# still pointed at it. On 2026-10-04 National Museum of Scotland was a grey
# card in Explore for exactly this reason: original, _md and _th all 404.

_coords = iter(range(1, 1000))
# The routes take the acting admin before the session, as every admin route
# does; called directly, both go by keyword.
_ADMIN = "images_admin@test.com"


def _keys(url):
    name = url.rsplit("/", 1)[1]
    return [name] + [main.variant_key(name, s) for s in main.IMAGE_VARIANTS]


def _on_disk(url):
    return all(os.path.isfile(_path(k)) for k in _keys(url))


def _gone(url):
    return not any(os.path.isfile(_path(k)) for k in _keys(url))


def _place_body(image_url):
    n = next(_coords)
    return dict(latitude=55.9 + n / 1000, longitude=-3.19 - n / 1000,
                place_name=f"Shared spot {n}", image_url=image_url)


@pytest.fixture
def shared():
    """A place and a highlight made from it, so both rows hold one upload."""
    url = main.save_upload_image(_Upload(_photo_bytes()))
    db = main.SessionLocal()
    place = main.create_admin_place(
        main.PlaceCreateSchema(**_place_body(url)), actor=_ADMIN, db=db)
    hl = main.create_highlight(
        main.HighlightCreateSchema(title="", place_id=place.id),
        actor=_ADMIN, db=db)
    assert hl.image_url == place.image_url == url, "the highlight shares the file"
    made = [url]
    yield db, place, hl, url, made
    db.close()
    for u in made:
        for k in _keys(u):
            try:
                os.remove(_path(k))
            except OSError:
                pass


def test_deleting_a_highlight_keeps_the_photo_its_spot_still_shows(shared):
    db, _place, hl, url, _ = shared
    main.delete_highlight(hl.id, actor=_ADMIN, db=db)
    assert _on_disk(url), "the spot's photo was deleted along with the highlight"


def test_replacing_a_highlight_image_keeps_the_spots_photo(shared):
    db, place, hl, url, made = shared
    new = main.save_upload_image(_Upload(_photo_bytes(900, 600)))
    made.append(new)
    main.update_highlight(hl.id, main.HighlightCreateSchema(
        title="Museum", image_url=new, place_id=place.id),
        actor=_ADMIN, db=db)
    assert _on_disk(url), "the spot's photo went with the highlight's old image"
    assert _on_disk(new)


def test_replacing_a_spots_photo_keeps_the_one_a_highlight_still_shows(shared):
    db, place, _hl, url, made = shared
    new = main.save_upload_image(_Upload(_photo_bytes(900, 600)))
    made.append(new)
    body = _place_body(new)
    body.update(latitude=place.latitude, longitude=place.longitude)
    main.update_admin_place(place.id, main.PlaceCreateSchema(**body),
                            actor=_ADMIN, db=db)
    assert _on_disk(url), "Home's highlight lost its image to a spot edit"


def test_the_last_row_to_let_go_of_a_shared_upload_deletes_it(shared):
    db, place, hl, url, _ = shared
    main.delete_admin_place(place.id, actor=_ADMIN, db=db)
    assert _on_disk(url), "the highlight still shows this file"
    main.delete_highlight(hl.id, actor=_ADMIN, db=db)
    assert _gone(url), "nothing references it any more, so it is an orphan"


def test_the_same_key_written_as_an_absolute_url_still_counts(shared):
    # The client meets three spellings of one object (ApiConfig.mediaPath
    # exists to undo them); a row holding the CDN form still shows the file.
    db, place, hl, url, _ = shared
    place.image_url = "https://media.goyonders.com/" + url.rsplit("/", 1)[1]
    db.commit()
    main.delete_highlight(hl.id, actor=_ADMIN, db=db)
    assert _on_disk(url), "the spot still shows this file under its CDN URL"


def test_deleting_a_destination_keeps_a_photo_a_spot_still_shows(shared):
    db, _place, _hl, url, _ = shared
    dest = main.create_destination(main.DestinationCreateSchema(
        title="Edinburgh", price="", image_url=url), actor=_ADMIN, db=db)
    main.delete_destination(dest.id, actor=_ADMIN, db=db)
    assert _on_disk(url)


def test_deleting_a_spot_still_removes_its_visit_photos():
    url = main.save_upload_image(_Upload(_photo_bytes(900, 600)))
    db = main.SessionLocal()
    try:
        place = main.create_admin_place(
            main.PlaceCreateSchema(**_place_body(None)), actor=_ADMIN, db=db)
        db.add(main.VisitPhoto(user_email="t@example.com", place_id=place.id,
                               image_url=url, created_at="2026-10-04"))
        db.commit()
        main.delete_admin_place(place.id, actor=_ADMIN, db=db)
        assert _gone(url), "a traveller's photo of a deleted spot was orphaned"
    finally:
        db.close()
        for k in _keys(url):
            try:
                os.remove(_path(k))
            except OSError:
                pass


def test_a_failed_lookup_keeps_the_file_and_the_saved_edit(shared, monkeypatch):
    db, place, _hl, url, made = shared
    new = main.save_upload_image(_Upload(_photo_bytes(900, 600)))
    made.append(new)

    def boom(*_a, **_k):
        raise RuntimeError("pooler went away")

    monkeypatch.setattr(main, "_upload_in_use", boom)
    body = _place_body(new)
    body.update(latitude=place.latitude, longitude=place.longitude)
    saved = main.update_admin_place(place.id, main.PlaceCreateSchema(**body),
                                  actor=_ADMIN, db=db)
    assert saved.image_url == new, "the committed edit must still serialise"
    assert _on_disk(url), "an unanswered lookup must keep the file"


def test_every_image_column_is_checked_before_a_shared_file_is_deleted():
    import reconcile_media
    checked = {(c.class_.__tablename__, c.key) for c in main._upload_columns()}
    stored = {(t.name, col.name) for t in main.Base.metadata.tables.values()
              for col in t.columns if col.name.endswith(("image_url", "photo_url"))}
    assert stored <= checked, \
        f"add these to _upload_columns, or their shared files can be deleted: " \
        f"{sorted(stored - checked)}"
    # The report of files nothing uses cannot import main, so it has a list of
    # its own: a column missing there is reported as rubbish to delete.
    listed = {f"SELECT {col} FROM {table} WHERE {col} IS NOT NULL"
              for table, col in checked}
    assert listed <= set(reconcile_media.REFERENCE_QUERIES), \
        f"add these to reconcile_media.REFERENCE_QUERIES: " \
        f"{sorted(listed - set(reconcile_media.REFERENCE_QUERIES))}"


def test_an_unshared_highlight_image_is_still_cleaned_up():
    url = main.save_upload_image(_Upload(_photo_bytes(900, 600)))
    db = main.SessionLocal()
    try:
        hl = main.create_highlight(
            main.HighlightCreateSchema(title="Own image", image_url=url),
            actor=_ADMIN, db=db)
        main.delete_highlight(hl.id, actor=_ADMIN, db=db)
        assert _gone(url), "a file only the highlight used must not be orphaned"
    finally:
        db.close()
        for k in _keys(url):
            try:
                os.remove(_path(k))
            except OSError:
                pass
