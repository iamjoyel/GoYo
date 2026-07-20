"""GoYo — production initialization / data cleanse.

Wipes ALL demo data (sample users, spots, images, coin ledger, connect
data, itineraries) and leaves a clean, minimal, production-ready database:

  * the admin operator account (admin@goyo.com) — required for the panel
  * exactly one test user (test@goyo.com)
  * the functional category catalogue (kept as-is)
  * essential home-screen config
  * reference constants (countries + dial codes, languages) in app_config

It also empties the uploads/ folder and resets the coin economy to zero
(deleting the sealed ledger rows; the app recreates a fresh sealed vault on
next start and mints the test user's baseline grant).

DESTRUCTIVE. Back up goyo.db and uploads/ first. Run explicitly:

    python production_init.py --yes
"""
import json
import os
import sqlite3
import sys
from datetime import datetime

import bcrypt

DB_PATH = os.path.join(os.path.dirname(__file__), "goyo.db")
UPLOADS_DIR = os.path.join(os.path.dirname(__file__), "uploads")

KEEP_ADMIN_EMAIL = "admin@goyo.com"
TEST_USER = {
    "user_name": "test_user",
    "email": "test@goyo.com",
    "password": "test1234",   # change after first login
}

# Tables emptied completely (all user-generated + demo content).
WIPE_TABLES = [
    "places", "place_categories", "saved_places", "place_visits",
    "visit_photos", "place_ratings", "saved_itineraries",
    "highlights", "destinations", "deletion_requests", "login_events",
    "referrals", "deleted_accounts",
    "user_coins", "global_vault",
    "connect_profiles", "connect_matches", "connect_messages",
    "connect_swipes", "connect_reports", "connect_notifications",
    "connect_intros", "connect_image_hashes",
]

# Compact reference constants seeded into app_config (JSON). The app does
# not consume these yet — they are scaffolding for country/phone/language
# selectors. Extend freely.
REF_COUNTRIES = [
    {"name": "United States", "iso2": "US", "dial": "+1"},
    {"name": "United Kingdom", "iso2": "GB", "dial": "+44"},
    {"name": "India", "iso2": "IN", "dial": "+91"},
    {"name": "Canada", "iso2": "CA", "dial": "+1"},
    {"name": "Australia", "iso2": "AU", "dial": "+61"},
    {"name": "Germany", "iso2": "DE", "dial": "+49"},
    {"name": "France", "iso2": "FR", "dial": "+33"},
    {"name": "Spain", "iso2": "ES", "dial": "+34"},
    {"name": "Italy", "iso2": "IT", "dial": "+39"},
    {"name": "Netherlands", "iso2": "NL", "dial": "+31"},
    {"name": "Japan", "iso2": "JP", "dial": "+81"},
    {"name": "China", "iso2": "CN", "dial": "+86"},
    {"name": "Singapore", "iso2": "SG", "dial": "+65"},
    {"name": "United Arab Emirates", "iso2": "AE", "dial": "+971"},
    {"name": "Brazil", "iso2": "BR", "dial": "+55"},
    {"name": "Mexico", "iso2": "MX", "dial": "+52"},
    {"name": "South Africa", "iso2": "ZA", "dial": "+27"},
    {"name": "Nigeria", "iso2": "NG", "dial": "+234"},
    {"name": "New Zealand", "iso2": "NZ", "dial": "+64"},
    {"name": "Ireland", "iso2": "IE", "dial": "+353"},
]
REF_LANGUAGES = [
    {"code": "en", "name": "English"},
    {"code": "es", "name": "Spanish"},
    {"code": "fr", "name": "French"},
    {"code": "de", "name": "German"},
    {"code": "it", "name": "Italian"},
    {"code": "pt", "name": "Portuguese"},
    {"code": "hi", "name": "Hindi"},
    {"code": "zh", "name": "Chinese"},
    {"code": "ja", "name": "Japanese"},
    {"code": "ar", "name": "Arabic"},
]


def _count(cur, table):
    try:
        return cur.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]
    except sqlite3.OperationalError:
        return None


def main():
    if "--yes" not in sys.argv:
        print("Refusing to run without --yes (this DELETES data). "
              "Back up goyo.db + uploads/ first.")
        sys.exit(1)
    if not os.path.exists(DB_PATH):
        print(f"No database at {DB_PATH}")
        sys.exit(1)

    con = sqlite3.connect(DB_PATH)
    cur = con.cursor()

    print("== BEFORE ==")
    for t in ["users", "places", "categories", "user_coins", "app_config"]:
        print(f"  {t}: {_count(cur, t)}")

    # 1. Empty all demo/content tables.
    for t in WIPE_TABLES:
        try:
            cur.execute(f"DELETE FROM {t}")
        except sqlite3.OperationalError:
            pass  # table may not exist in this build

    # 2. Users: keep the admin, drop everyone else, add one clean test user.
    cur.execute("DELETE FROM users WHERE lower(email) != ?",
                (KEEP_ADMIN_EMAIL.lower(),))
    cur.execute("DELETE FROM users WHERE lower(email) = ?",
                (TEST_USER["email"].lower(),))
    pw_hash = bcrypt.hashpw(TEST_USER["password"].encode(),
                            bcrypt.gensalt()).decode()
    joined = datetime.utcnow().strftime("%b %d, %Y")
    cur.execute(
        "INSERT INTO users (user_name, email, password, role, status, joined) "
        "VALUES (?, ?, ?, 'User', 'Active', ?)",
        (TEST_USER["user_name"], TEST_USER["email"], pw_hash, joined),
    )

    # 3. app_config: drop everything except the coin-model flag, so the app
    #    re-seeds clean essential config on next start.
    cur.execute("DELETE FROM app_config WHERE key != 'coin_model'")
    now_iso = datetime.utcnow().isoformat()
    cur.executemany(
        "INSERT INTO app_config (key, value) VALUES (?, ?)",
        [
            ("ref_countries", json.dumps(REF_COUNTRIES)),
            ("ref_languages", json.dumps(REF_LANGUAGES)),
            ("initialized_at", now_iso),
        ],
    )

    # 4. Reset AUTOINCREMENT counters for wiped tables (fresh IDs from 1).
    try:
        placeholders = ",".join("?" for _ in WIPE_TABLES)
        cur.execute(
            f"DELETE FROM sqlite_sequence WHERE name IN ({placeholders})",
            WIPE_TABLES,
        )
    except sqlite3.OperationalError:
        pass

    con.commit()

    print("== AFTER ==")
    for t in ["users", "places", "categories", "user_coins",
              "global_vault", "app_config"]:
        print(f"  {t}: {_count(cur, t)}")
    for row in cur.execute("SELECT user_name, email, role, status FROM users"):
        print("  kept user:", row)
    con.close()

    # 5. Empty the uploads folder (images belonged to the wiped places/users).
    removed = 0
    if os.path.isdir(UPLOADS_DIR):
        for fn in os.listdir(UPLOADS_DIR):
            fp = os.path.join(UPLOADS_DIR, fn)
            if os.path.isfile(fp):
                os.remove(fp)
                removed += 1
    print(f"uploads/: removed {removed} files")
    print("\nDone. Restart the backend with GOYO_SEED_SAMPLE=0 to keep it "
          "clean. The app will create a fresh sealed vault and mint the "
          "test user's baseline grant on start.")


if __name__ == "__main__":
    main()
