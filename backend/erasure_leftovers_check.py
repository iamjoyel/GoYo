"""Read-only report: personal data that account erasure should have removed.

Why it exists (iamjoyel/GoYo#165): the erase missed rows whose address had been
stored with capitals, and failed outright for a second traveller who had
reported the same person. Both are fixed, but the sweep never goes back to an
account it has already erased. This lists what is still there:

  * accounts marked erased whose address is still in some table, with how many
    chat messages and how many photos and voice notes that leaves behind;
  * accounts more than two days past their restore date and still not erased,
    with the reason when the record is held for review.

An erased address that an account holds again is counted but not judged: the
rows under it may be the new account's own.

It WRITES NOTHING: on Postgres the transaction is READ ONLY, and it does not
import main.py, which would run the schema setup and the startup backfills. It
prints numbers of deleted_accounts records, never an address, so the output can
be shared.

Run it where the production env is, on the VM:

    docker compose exec backend python erasure_leftovers_check.py

or, while the running image does not have this file yet:

    docker compose exec -T backend python - < erasure_leftovers_check.py

Exit status 0 means nothing was found, 1 means something was, and 2 means it
could not run.
"""
import argparse
import os
import sys
from datetime import datetime, timedelta, timezone

try:
    from dotenv import find_dotenv, load_dotenv
    # From the working directory: read from stdin, this has no file of its own
    # for dotenv to start at, and it would crash looking for one.
    load_dotenv(find_dotenv(usecwd=True))
except ImportError:  # pragma: no cover -- the image has it; a bare shell may not
    pass

from sqlalchemy import create_engine, text
from sqlalchemy.exc import SQLAlchemyError

# Every column that holds a traveller's address and that an erase must clear.
# test_deletion_identity pins this against main.ACCOUNT_EMAIL_COLUMNS. Not
# login_codes: anyone can ask for a code for an address after its erase.
ADDRESSES = (
    ("saved_itineraries", "user_email"), ("saved_places", "user_email"),
    ("place_visits", "user_email"), ("visit_photos", "user_email"),
    ("place_ratings", "user_email"), ("user_coins", "user_email"),
    ("generated_itineraries", "user_email"), ("behaviour_events", "user_email"),
    ("user_preference_profiles", "user_email"), ("login_events", "user_email"),
    ("app_feedback", "user_email"),
    ("connect_profiles", "user_email"),
    ("connect_swipes", "swiper_email"), ("connect_swipes", "target_email"),
    ("connect_matches", "user_a"), ("connect_matches", "user_b"),
    ("connect_messages", "sender_email"),
    ("connect_master_keys", "user_email"), ("connect_chat_keys", "user_email"),
    ("connect_message_likes", "user_email"),
    ("connect_reports", "reporter_email"), ("connect_reports", "reported_email"),
    ("mesh_reports", "reporter_email"),
    ("connect_blocks", "blocker_email"), ("connect_blocks", "blocked_email"),
    ("connect_image_hashes", "user_email"),
    ("connect_notifications", "user_email"),
    ("connect_intros", "sender_email"), ("connect_intros", "target_email"),
    ("connect_mutes", "user_email"),
    ("nearby_device_keys", "user_email"), ("nearby_key_challenges", "user_email"),
    ("nearby_preferences", "user_email"),
    ("nearby_blocks", "blocker_email"), ("nearby_blocks", "blocked_email"),
    ("nearby_link_consents", "uploaded_by"),
    ("safety_reports", "reporter_email"), ("safety_reports", "reported_email"),
    ("risk_signals", "subject_email"),
    ("moderation_actions", "subject_email"), ("moderation_appeals", "user_email"),
    ("referrals", "referrer_email"), ("referrals", "referred_email"),
    ("support_messages", "user_email"), ("support_threads", "user_email"),
    ("push_devices", "user_email"), ("places", "created_by"),
    ("deletion_requests", "email"),
)

# The sweep runs daily, so an erase is late only once it has missed a day.
GRACE = timedelta(days=2)

# One row per erased address, by its newest erased record; `held` when a users
# row has the address now.
_ERASED = """
    SELECT g.id AS id, g.addr AS addr,
           EXISTS (SELECT 1 FROM users u
                   WHERE lower(trim(u.email)) = g.addr) AS held
    FROM (SELECT max(d.id) AS id, lower(trim(d.email)) AS addr
          FROM deleted_accounts d
          WHERE d.purged_at IS NOT NULL AND d.restored IS NOT TRUE
            AND trim(d.email) <> ''
          GROUP BY lower(trim(d.email))) g"""

# The chats an erased address is still one side of.
_CHATS = f"""
    SELECT DISTINCT e.id AS id, m.id AS match_id
    FROM ({_ERASED}) e JOIN connect_matches m
      ON lower(trim(m.user_a)) = e.addr OR lower(trim(m.user_b)) = e.addr
    WHERE NOT e.held"""


def _past(value, limit) -> bool:
    """Whether an ISO time is before `limit`. One that is missing or cannot be
    read counts as past, which is how the app reads it."""
    try:
        when = datetime.fromisoformat(value)
    except (TypeError, ValueError):
        return True
    if when.tzinfo is None:
        when = when.replace(tzinfo=timezone.utc)
    return when < limit


def find(conn) -> dict:
    """{"erased": how many addresses, "reused": [record id], "leftovers":
    {record id: {"rows": {"table.column": n}, "chat_messages": n, "files": n}},
    "overdue": [{"id", "restore_until", "held_reason"}]}"""
    def counts(sql):
        return {i: n for i, n in conn.execute(text(sql)) if n}

    erased = conn.execute(text(_ERASED)).fetchall()
    left: dict = {}

    def of(rec_id):
        return left.setdefault(rec_id,
                               {"rows": {}, "chat_messages": 0, "files": 0})

    for table, column in ADDRESSES:
        for rec_id, n in counts(
                f"SELECT e.id, count(*) FROM ({_ERASED}) e JOIN {table} t "
                f"ON lower(trim(t.{column})) = e.addr "
                f"WHERE NOT e.held GROUP BY e.id").items():
            of(rec_id)["rows"][f"{table}.{column}"] = n
    # What only those rows lead to: the other person's half of the chat, and
    # the objects in storage.
    for rec_id, n in counts(
            f"SELECT c.id, count(*) FROM ({_CHATS}) c JOIN connect_messages x "
            f"ON x.match_id = c.match_id GROUP BY c.id").items():
        of(rec_id)["chat_messages"] = n
    clips = (f"SELECT e.id AS id, x.audio_url AS url FROM ({_ERASED}) e "
             f"JOIN connect_messages x ON lower(trim(x.sender_email)) = e.addr "
             f"WHERE NOT e.held UNION "
             f"SELECT c.id, x.audio_url FROM ({_CHATS}) c "
             f"JOIN connect_messages x ON x.match_id = c.match_id")
    photos = [f"SELECT e.id AS id, x.{column} AS url FROM ({_ERASED}) e "
              f"JOIN {table} x ON lower(trim(x.user_email)) = e.addr "
              f"WHERE NOT e.held"
              for table, column in (("connect_profiles", "main_image_url"),
                                    ("connect_profiles", "profile_image_url"),
                                    ("connect_profiles", "traveler_image_url"),
                                    ("visit_photos", "image_url"))]
    for rec_id, n in counts(
            f"SELECT f.id, count(*) FROM ({' UNION '.join([clips, *photos])}) f "
            f"WHERE f.url LIKE '/uploads/%' GROUP BY f.id").items():
        of(rec_id)["files"] = n

    limit = datetime.now(timezone.utc) - GRACE
    overdue = [dict(r._mapping) for r in conn.execute(text(
        "SELECT id, restore_until, held_reason FROM deleted_accounts "
        "WHERE purged_at IS NULL AND restored IS NOT TRUE ORDER BY id"))
        if _past(r.restore_until, limit)]
    return {"erased": len(erased), "leftovers": left,
            "reused": sorted(r.id for r in erased if r.held),
            "overdue": overdue}


def _report(found, stream) -> None:
    def say(line=""):
        print(line, file=stream)

    left = found["leftovers"]
    judged = found["erased"] - len(found["reused"])
    say(f"{judged} erased address(es) checked, {len(left)} with data left.")
    for rec_id, what in sorted(left.items()):
        say(f"\n  record {rec_id}: {what['chat_messages']} chat message(s), "
            f"{what['files']} photo(s) and voice note(s)")
        for where, n in what["rows"].items():
            say(f"    {where}: {n}")
    if found["reused"]:
        say(f"\n{len(found['reused'])} erased address(es) are in use again and "
            f"were not judged: records "
            f"{', '.join(map(str, found['reused']))}")
    say(f"\n{len(found['overdue'])} account(s) past the restore date and not "
        f"erased.")
    for r in found["overdue"]:
        say(f"  record {r['id']}: due {r['restore_until'] or 'at once'}, "
            + (f"held for review: {r['held_reason']}" if r["held_reason"]
               else "not held on the record; see account_purge_failed and "
                    "account_purge_held in the audit log"))


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.parse_args(argv)
    url = os.environ.get("GOYO_DATABASE_URL")
    if not url:
        print("GOYO_DATABASE_URL is not set", file=sys.stderr)
        return 2
    try:
        engine = create_engine(url)
        with engine.connect() as conn:
            if engine.dialect.name == "postgresql":
                conn.execute(text("SET TRANSACTION READ ONLY"))
            found = find(conn)
            conn.rollback()
    except SQLAlchemyError as exc:
        # The type only: the message can quote the connection string.
        print(f"could not run: {type(exc).__name__}", file=sys.stderr)
        return 2
    _report(found, sys.stdout)
    return 1 if found["leftovers"] or found["overdue"] else 0


if __name__ == "__main__":
    sys.exit(main())
