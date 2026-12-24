"""Read-only report: objects in the R2 bucket that no database row points at.

Why it exists (owner report, 2026-11-20): until media_deletion_jobs, account
purge deleted photos with a helper that ignored R2 errors and then deleted the
rows naming them. Any delete that failed left the photo in the bucket, public
at its media URL, with nothing in the database that still knows its key. The
same helper served replaced avatars and Connect photos, and voice clips had
their own copy of it. This lists what that can have left behind, so the owner
can review it before anything is removed.

It DELETES NOTHING, writes nothing to the database (the transaction is read
only on Postgres) and only lists the bucket. It does not import main.py, which
would run the schema setup and the coin backfill.

What it can and cannot say. Once the rows are gone, nothing records whose an
object was, so "belongs to a purged account" cannot be proven object by object.
Every unreferenced object is reported with what CAN be said about it:

  in_flight      uploaded in the last 24 h; may still be about to be attached
  queued         named by an open media_deletion_job; the worker has it
  admin_upload   uploaded through /api/admin/upload (audited), so public content
                 an admin uploaded but never used, not a traveller's photo
  voice          an unreferenced voice clip; the nightly orphan sweep deletes
                 these by itself
  unattributed   none of the above: the candidates. Leftovers of purged
                 accounts and of failed replace-deletes are in here. Objects
                 dated before an account's purge (the `purges` section) are the
                 most likely ones.

Run it where the production env is, e.g. on the VM inside the container:

    docker compose exec backend python reconcile_media.py --out /tmp/media.csv
    docker compose cp backend:/tmp/media.csv ./media.csv

or from backend/ on a machine whose backend/.env holds the production
GOYO_DATABASE_URL and GOYO_R2_* values (it reads .env like the app does):

    python reconcile_media.py --out media.csv

A summary goes to stderr; the CSV has one row per stored object group (an
original with its _md/_th variants, or one voice clip).
"""
import argparse
import csv
import json
import os
import re
import sys
from collections import defaultdict
from datetime import datetime, timedelta, timezone

try:
    from dotenv import load_dotenv
    load_dotenv()
except ImportError:  # pragma: no cover -- the image has it; a bare shell may not
    pass

from sqlalchemy import create_engine, text

VARIANT = re.compile(r"^(?P<stem>.+)_(?:md|th)\.webp$")
IN_FLIGHT = timedelta(hours=24)

# Every column that holds an upload, as main._upload_columns() lists them, plus
# app_config's hero image and the voice clips.
REFERENCE_QUERIES = [
    "SELECT image_url FROM places WHERE image_url IS NOT NULL",
    "SELECT image_url FROM highlights WHERE image_url IS NOT NULL",
    "SELECT image_url FROM destinations WHERE image_url IS NOT NULL",
    "SELECT profile_image_url FROM users WHERE profile_image_url IS NOT NULL",
    "SELECT main_image_url FROM connect_profiles WHERE main_image_url IS NOT NULL",
    "SELECT profile_image_url FROM connect_profiles WHERE profile_image_url IS NOT NULL",
    "SELECT traveler_image_url FROM connect_profiles WHERE traveler_image_url IS NOT NULL",
    "SELECT image_url FROM visit_photos WHERE image_url IS NOT NULL",
    "SELECT photo_url FROM connect_groups WHERE photo_url IS NOT NULL",
    "SELECT value FROM app_config WHERE key = 'hero_image' AND value IS NOT NULL",
    "SELECT audio_url FROM connect_messages WHERE audio_url IS NOT NULL",
]


def group_of(key: str) -> str:
    """The group an object belongs to: a voice clip is its own; an image's
    _md/_th variants belong to the original's stem."""
    if key.startswith("voice/"):
        return key
    m = VARIANT.match(key)
    return m.group("stem") if m else key.rsplit(".", 1)[0]


def referenced_groups(conn) -> set:
    """The group of every stored reference. Matched on the key's tail, like
    main._upload_in_use: "/uploads/<key>", "<api>/uploads/<key>" and
    "<cdn>/<key>" all count, and over-matching can only keep an object."""
    groups = set()
    for sql in REFERENCE_QUERIES:
        for (value,) in conn.execute(text(sql)):
            if not isinstance(value, str) or not value:
                continue
            if "/voice/" in value:
                groups.add("voice/" + value.rsplit("/voice/", 1)[1])
            else:
                groups.add(group_of(value.rsplit("/", 1)[-1]))
    return groups


def _table_exists(conn, name: str) -> bool:
    if conn.dialect.name == "sqlite":
        return bool(conn.execute(text(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name=:n"),
            {"n": name}).first())
    return bool(conn.execute(text("SELECT to_regclass(:n)"), {"n": name}).scalar())


def queued_groups(conn) -> set:
    if not _table_exists(conn, "media_deletion_jobs"):
        return set()
    groups = set()
    for (keys,) in conn.execute(text(
            "SELECT keys FROM media_deletion_jobs WHERE status <> 'done'")):
        for key in json.loads(keys or "[]"):
            groups.add(group_of(key))
    return groups


def admin_upload_groups(conn) -> set:
    groups = set()
    for (target,) in conn.execute(text(
            "SELECT target FROM audit_logs WHERE action = 'admin_upload'")):
        if isinstance(target, str) and target:
            groups.add(group_of(target.rsplit("/", 1)[-1]))
    return groups


def purges(conn) -> list:
    """When accounts were purged: the window that leftovers would predate."""
    rows = conn.execute(text(
        "SELECT purged_at FROM deleted_accounts WHERE purged_at IS NOT NULL "
        "ORDER BY purged_at")).all()
    return [r[0] for r in rows]


def list_bucket():
    """Every object in the bucket: key -> (size, last modified). List only."""
    import boto3
    from botocore.config import Config
    client = boto3.client(
        "s3",
        endpoint_url=os.environ["GOYO_R2_ENDPOINT"],
        aws_access_key_id=os.environ["GOYO_R2_ACCESS_KEY_ID"],
        aws_secret_access_key=os.environ["GOYO_R2_SECRET_ACCESS_KEY"],
        region_name="auto",
        config=Config(signature_version="s3v4"),
    )
    objects = {}
    for page in client.get_paginator("list_objects_v2").paginate(
            Bucket=os.environ["GOYO_R2_BUCKET"]):
        for obj in page.get("Contents", []):
            objects[obj["Key"]] = (obj["Size"], obj["LastModified"])
    return objects


def classify(objects: dict, referenced: set, queued: set, admin: set,
             now: datetime) -> list:
    """One row per unreferenced group, most recent first."""
    groups = defaultdict(list)
    for key, (size, modified) in objects.items():
        groups[group_of(key)].append((key, size, modified))
    rows = []
    for group, members in groups.items():
        if group in referenced:
            continue
        newest = max(m for _, _, m in members)
        if now - newest < IN_FLIGHT:
            kind = "in_flight"
        elif group in queued:
            kind = "queued"
        elif group in admin:
            kind = "admin_upload"
        elif group.startswith("voice/"):
            kind = "voice"
        else:
            kind = "unattributed"
        rows.append({
            "kind": kind,
            "group": group,
            "keys": " ".join(sorted(k for k, _, _ in members)),
            "bytes": sum(s for _, s, _ in members),
            "last_modified": newest.isoformat(),
        })
    rows.sort(key=lambda r: r["last_modified"], reverse=True)
    return rows


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--out", help="CSV file to write (default: stdout)")
    args = parser.parse_args(argv)

    missing = [v for v in ("GOYO_DATABASE_URL", "GOYO_R2_ENDPOINT",
                           "GOYO_R2_ACCESS_KEY_ID", "GOYO_R2_SECRET_ACCESS_KEY",
                           "GOYO_R2_BUCKET") if not os.getenv(v)]
    if missing:
        print(f"missing environment: {', '.join(missing)}", file=sys.stderr)
        return 2

    engine = create_engine(os.environ["GOYO_DATABASE_URL"])
    with engine.connect() as conn:
        if conn.dialect.name == "postgresql":
            conn.execute(text("SET TRANSACTION READ ONLY"))
        referenced = referenced_groups(conn)
        queued = queued_groups(conn)
        admin = admin_upload_groups(conn)
        purged = purges(conn)
        conn.rollback()
    engine.dispose()

    objects = list_bucket()
    rows = classify(objects, referenced, queued, admin,
                    datetime.now(timezone.utc))

    fields = ["kind", "group", "keys", "bytes", "last_modified"]
    out = open(args.out, "w", newline="", encoding="utf-8") if args.out else sys.stdout
    try:
        writer = csv.DictWriter(out, fieldnames=fields)
        writer.writeheader()
        writer.writerows(rows)
    finally:
        if args.out:
            out.close()

    totals = defaultdict(lambda: [0, 0])
    for r in rows:
        totals[r["kind"]][0] += 1
        totals[r["kind"]][1] += r["bytes"]
    print(f"objects in bucket: {len(objects)}; referenced groups: {len(referenced)}",
          file=sys.stderr)
    for kind in ("unattributed", "voice", "admin_upload", "queued", "in_flight"):
        n, size = totals.get(kind, (0, 0))
        print(f"  {kind:13} {n:6} groups  {size / 1e6:8.2f} MB", file=sys.stderr)
    if purged:
        print(f"purges: {len(purged)} accounts, {purged[0]} .. {purged[-1]}",
              file=sys.stderr)
    print("Nothing was deleted.", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
