"""Find stored animations that still carry metadata, and (with --apply) replace them.

Why it exists (owner report, 2026-11-20): until animated_images.py, every GIF and
every animated WebP or PNG was stored byte for byte, so whatever the sender's
phone or editor left in it (EXIF with GPS, XMP, comments) is public at its media
URL. New uploads are now rebuilt from their frames. This finds the old ones.

DRY RUN BY DEFAULT: it reads every upload a database row points at (the columns
main._upload_columns() lists, plus app_config's hero image), and reports each GIF
and each animated WebP or PNG with the blocks it carries beyond its pictures.
Nothing is written. Each line says what --apply would do:

  replace    carries metadata; --apply writes a clean copy
  refused    carries metadata, but the sanitizer will not take it (over the
             frame or pixel limit, or corrupt): left alone, for the owner
  clean      already holds nothing but its frames
  missing    a row points at it but the object is gone

--apply, for each `replace`:

  1. writes the clean animation under a NEW key (and _md/_th for WebP/PNG). The
     old key cannot be rewritten in place: originals are served with
     `max-age=31536000, immutable`, so the CDN and every client that has it
     would go on showing the old bytes for up to a year;
  2. points every row that held the old key at the new one, in one commit,
     matching each stored value exactly (a row changed since the scan is left
     alone, and its new copy is released again);
  3. releases the old key with main.release_upload, which deletes the original
     and its variants once no row holds them.

The CDN purge: until PR iamjoyel/GoYo#93 is merged, release_upload deletes from
the bucket only, and Cloudflare keeps serving a cached copy of the old URL. The
URLs to purge are printed at the end; purge them in the Cloudflare dashboard
(Caching > Configuration > Purge Cache > Custom Purge, by URL).
TODO(#93): once #93 is merged, release_upload queues a media deletion job that
purges these URLs itself (with GOYO_CF_ZONE_ID / GOYO_CF_PURGE_TOKEN set), and
the printed list is only a record.

Run it on the VM, inside the container, dry run first:

    docker compose exec backend python reprocess_animations.py
    docker compose exec backend python reprocess_animations.py --apply

Importing main runs its usual start-up (schema check, seeding guards), exactly
as backfill_image_variants.py does; it is safe to run beside the live API.
"""
import argparse
import io
import sys
import uuid

from sqlalchemy import select, update

import animated_images
import main

KINDS = ("gif", "webp", "png")


def key_of(value):
    """The storage key a stored value names, when it is one of ours and could be
    an animation: "/uploads/<key>", "<api>/uploads/<key>" or "<cdn>/<key>"."""
    if not isinstance(value, str) or not value:
        return None
    if "/uploads/" in value:
        tail = value.rsplit("/uploads/", 1)[1]
    elif main.R2_PUBLIC_BASE and value.startswith(main.R2_PUBLIC_BASE + "/"):
        tail = value[len(main.R2_PUBLIC_BASE) + 1:]
    else:
        return None                       # an OAuth avatar, an external picture
    if not tail or "/" in tail or tail in (".", ".."):
        return None
    if tail.rsplit(".", 1)[-1].lower() not in KINDS:
        return None
    return tail


def references(db) -> dict:
    """{key: [(column, stored value), ...]} for every row that points at an upload."""
    columns = list(main._upload_columns()) + [main.AppConfig.value]
    refs = {}
    for column in columns:
        query = select(column).where(column.isnot(None)).distinct()
        if column is main.AppConfig.value:
            query = query.where(main.AppConfig.key == "hero_image")
        for (value,) in db.execute(query):
            key = key_of(value)
            if key:
                refs.setdefault(key, []).append((column, value))
    return refs


def read_object(key: str):
    """The object's bytes, or None when it is not there."""
    if main._USE_R2:
        try:
            body = main._r2_client().get_object(Bucket=main.R2_BUCKET, Key=key)["Body"]
            return body.read()
        except Exception as exc:          # noqa: BLE001
            resp = getattr(exc, "response", None) or {}
            code = str((resp.get("Error") or {}).get("Code", ""))
            status = (resp.get("ResponseMetadata") or {}).get("HTTPStatusCode")
            if code in ("NoSuchKey", "NotFound", "404") or status == 404:
                return None
            raise
    try:
        with open(f"uploads/{key}", "rb") as f:
            return f.read()
    except FileNotFoundError:
        return None


def inspect(key: str, data: bytes):
    """(status, detail, (clean bytes, first frame) or None) for one stored object."""
    from PIL import Image
    kind = key.rsplit(".", 1)[-1].lower()
    if kind != "gif":
        try:
            with Image.open(io.BytesIO(data)) as img:
                if not getattr(img, "is_animated", False):
                    return None, None, None     # a still: re-encoded since 2026-10-31
        except Exception:                       # noqa: BLE001
            return "refused", "not a readable image", None
    found = animated_images.foreign_blocks(data, kind)
    if not found:
        return "clean", "", None
    detail = "found: " + ", ".join(dict.fromkeys(found))
    try:
        result = animated_images.sanitize_animation(data, kind, main.MAX_UPLOAD_PIXELS)
    except animated_images.AnimationRefused as refused:
        return "refused", f"{detail}; sanitizer: {refused}", None
    return "replace", detail, result


def replace(key: str, refs: list, result) -> str:
    """Store the clean copy under a new key, move every row to it, release the
    old key. Returns the new key, or None when no row was moved."""
    clean, first = result
    kind = key.rsplit(".", 1)[-1].lower()
    new_key = f"{uuid.uuid4()}.{kind}"
    # TODO(#93): #93 gives a personal photo (profile, Connect, visit) a one-day
    # cache instead of a year. Once it is merged, pass its cache control here and
    # to _store_variants for a key that a personal column holds.
    main._put_object(new_key, clean, main._MIME_BY_KIND[kind])
    if kind != "gif":                     # GIFs have no derivatives, as at upload
        main._store_variants(new_key, first)
    moved = 0
    db = main.SessionLocal()
    try:
        for column, value in refs:
            new_value = value[:-len(key)] + new_key
            moved += db.execute(update(column.class_)
                                .where(column == value)
                                .values({column: new_value})).rowcount or 0
        db.commit()
    except Exception:
        db.rollback()
        main.release_upload(f"/uploads/{new_key}")
        raise
    finally:
        db.close()
    if not moved:
        main.release_upload(f"/uploads/{new_key}")
        return None
    main.release_upload(f"/uploads/{key}")
    return new_key


def public_urls(key: str) -> list:
    base = main.R2_PUBLIC_BASE or "/uploads"
    return [f"{base}/{k}" for k in [key] + [main.variant_key(key, s)
                                            for s in main.IMAGE_VARIANTS]]


def run(apply: bool, out=sys.stdout) -> dict:
    """Scan, and with `apply` replace. Returns the counts and the URLs to purge."""
    db = main.SessionLocal()
    try:
        refs = references(db)
    finally:
        db.close()
    counts = {"replace": 0, "replaced": 0, "refused": 0, "clean": 0,
              "missing": 0, "failed": 0}
    purge, moved = [], {}
    for key in sorted(refs):
        rows = ", ".join(sorted({f"{c.class_.__tablename__}.{c.key}"
                                 for c, _ in refs[key]}))
        data = read_object(key)
        if data is None:
            counts["missing"] += 1
            print(f"missing    {key}  rows: {rows}", file=out)
            continue
        status, detail, result = inspect(key, data)
        if status is None:
            continue
        counts[status] += 1
        print(f"{status:10} {key}  {detail}  rows: {rows}".rstrip(), file=out)
        if status != "replace" or not apply:
            continue
        try:
            new_key = replace(key, refs[key], result)
        except Exception as exc:          # noqa: BLE001
            counts["failed"] += 1
            print(f"  FAILED   {type(exc).__name__}: {exc}", file=out)
            continue
        if new_key is None:
            print("  skipped  no row still held it", file=out)
            continue
        counts["replaced"] += 1
        moved[key] = new_key
        purge += public_urls(key)
        if read_object(key) is not None:
            print("  WARNING  the old object is still stored; "
                  "the reconcile report will list it", file=out)
        print(f"  -> {new_key}", file=out)
    print(f"\n{counts['replace']} to replace, {counts['refused']} refused, "
          f"{counts['clean']} clean, {counts['missing']} missing", file=out)
    if not apply:
        print("Dry run: nothing was written. Re-run with --apply.", file=out)
    else:
        print(f"replaced {counts['replaced']}, failed {counts['failed']}", file=out)
        if purge:
            print("\nPurge these from the CDN (see the module docstring):", file=out)
            for url in purge:
                print(f"  {url}", file=out)
    return {"counts": counts, "purge": purge, "moved": moved}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--apply", action="store_true",
                        help="write clean copies and move the rows (default: report only)")
    report = run(parser.parse_args().apply)
    sys.exit(1 if report["counts"]["failed"] else 0)
