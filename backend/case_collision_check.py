"""Read-only report: accounts whose addresses differ only by case (or spaces).

Why it exists (owner report, 2026-11-25): two legacy users rows can hold one
address in two spellings, "Joe@x.com" and "joe@x.com". Sign-up and admin
create have refused that since #99's acquisition check, but older rows were
written before it. The code now keeps such a pair apart -- every owner-scoped
route goes by the token's account id (_caller_account in main.py) -- but a
normalised unique index on lower(users.email) must not be added while any pair
exists, and each pair needs a human decision. This lists them, and for each
account what it owns, so the owner can decide.

It WRITES NOTHING: on Postgres the transaction is READ ONLY, and it does not
import main.py, which would run the schema setup and the startup backfills.

Run it where the production env is, e.g. on the VM inside the container:

    docker compose exec backend python case_collision_check.py

or from backend/ on a machine whose backend/.env holds the production
GOYO_DATABASE_URL (it reads .env like the app does). Exit status 0 means no
pairs (the unique index is safe to consider); 1 means pairs were found;
2 means it could not run.

The SQL it runs is in .claude/workflow/owner-id-reads/prod-check.md, for
running by hand in the Supabase SQL editor instead.
"""
import argparse
import os
import sys

try:
    from dotenv import load_dotenv
    load_dotenv()
except ImportError:  # pragma: no cover -- the image has it; a bare shell may not
    pass

from sqlalchemy import create_engine, text

# The OWNED tables (rows owned by users.id). test_owner_case_collision pins
# this against main.OWNED_MODELS, so a new owned table cannot be left out.
OWNED_TABLES = (
    "saved_itineraries", "saved_places", "place_visits", "visit_photos",
    "place_ratings", "user_coins", "generated_itineraries", "behaviour_events",
    "user_preference_profiles", "login_events", "app_feedback",
)

# MOVED tables keyed by address: a case pair may SHARE these rows, because
# most writers store the lower-cased address. (table, column). Pinned against
# main.ACCOUNT_EMAIL_COLUMNS by the same test.
MOVED_KEYS = (
    ("connect_profiles", "user_email"),
    ("connect_matches", "user_a"),
    ("connect_matches", "user_b"),
    ("connect_notifications", "user_email"),
    ("support_messages", "user_email"),
    ("support_threads", "user_email"),
    ("push_devices", "user_email"),
    ("referrals", "referrer_email"),
    ("referrals", "referred_email"),
    ("connect_blocks", "blocker_email"),
    ("nearby_device_keys", "user_email"),
)

# Spaces count too: the guards strip before comparing, so " joe@x" and "joe@x"
# are the same claim.
_NORM = "lower(trim(email))"


def find_pairs(conn):
    """[(normalised address, [account dict, ...])] for every address held by
    more than one users row once case and surrounding spaces are ignored."""
    groups = conn.execute(text(
        f"SELECT {_NORM} AS addr, count(*) AS n FROM users "
        f"WHERE email IS NOT NULL GROUP BY {_NORM} HAVING count(*) > 1 "
        f"ORDER BY 1")).fetchall()
    out = []
    for addr, _n in groups:
        rows = conn.execute(text(
            "SELECT id, email, status, role, joined, email_since, token_version "
            f"FROM users WHERE {_NORM} = :a ORDER BY id"), {"a": addr}).fetchall()
        accounts = []
        for r in rows:
            acct = dict(r._mapping)
            acct["owned"] = {
                t: conn.execute(text(f"SELECT count(*) FROM {t} WHERE user_id = :u"),
                                {"u": r.id}).scalar()
                for t in OWNED_TABLES}
            acct["moved_exact"] = {
                f"{t}.{c}": conn.execute(
                    text(f"SELECT count(*) FROM {t} WHERE {c} = :e"),
                    {"e": r.email}).scalar()
                for t, c in MOVED_KEYS}
            accounts.append(acct)
        shared = {
            f"{t}.{c}": conn.execute(
                text(f"SELECT count(*) FROM {t} WHERE lower(trim({c})) = :a"),
                {"a": addr}).scalar()
            for t, c in MOVED_KEYS}
        out.append((addr, accounts, shared))
    return out


def _report(pairs, stream) -> None:
    if not pairs:
        print("No users rows share an address once case and spaces are ignored.",
              file=stream)
        return
    print(f"{len(pairs)} address(es) held by more than one account:", file=stream)
    for addr, accounts, shared in pairs:
        # The address is the owner's own data, printed to the owner's terminal.
        print(f"\n== {addr}", file=stream)
        for a in accounts:
            owned = {t: n for t, n in a["owned"].items() if n}
            moved = {k: n for k, n in a["moved_exact"].items() if n}
            print(f"  id={a['id']} email={a['email']!r} status={a['status']} "
                  f"role={a['role']} joined={a['joined']} "
                  f"email_since={a['email_since']} tv={a['token_version']}",
                  file=stream)
            print(f"    owned rows: {owned or 'none'}", file=stream)
            print(f"    address-keyed rows in exactly this spelling: {moved or 'none'}",
                  file=stream)
        both = {k: n for k, n in shared.items() if n}
        print(f"  address-keyed rows matching the address in ANY spelling "
              f"(possibly shared): {both or 'none'}", file=stream)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.parse_args(argv)
    url = os.environ.get("GOYO_DATABASE_URL")
    if not url:
        print("GOYO_DATABASE_URL is not set", file=sys.stderr)
        return 2
    engine = create_engine(url)
    with engine.connect() as conn:
        if engine.dialect.name == "postgresql":
            conn.execute(text("SET TRANSACTION READ ONLY"))
        pairs = find_pairs(conn)
        conn.rollback()
    _report(pairs, sys.stdout)
    return 1 if pairs else 0


if __name__ == "__main__":
    sys.exit(main())
