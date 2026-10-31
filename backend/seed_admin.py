"""Create the initial admin account in whatever GOYO_DATABASE_URL points to.

Importing `main` first builds the schema (create_all) and seeds the essential
data (categories + home config). This script then adds the admin login, which
seed_data() itself skips in production (GOYO_SEED_SAMPLE=0).

Safe to re-run: it does nothing if the admin already exists.

    venv/Scripts/python.exe seed_admin.py
    # optional: GOYO_ADMIN_PASSWORD=... to set a password. Unset means a random one
    # nobody is told: an admin signs in with an emailed code, never a password.
"""
import os
import secrets
from dotenv import load_dotenv

load_dotenv()

# Importing main runs create_all + seed_data against GOYO_DATABASE_URL.
import main
from main import SessionLocal, User, get_password_hash

ADMIN_EMAIL = "admin@goyo.com"
# No known default. An admin signs in with the emailed code (main.login_user refuses
# a password for the Admin role -- audit 2026-10-31, finding 4), so this only has to
# be a password nobody can guess: unset means a random one that is never shown.
ADMIN_PW = os.getenv("GOYO_ADMIN_PASSWORD") or secrets.token_urlsafe(24)


def seed_admin():
    db = SessionLocal()
    try:
        existing = db.query(User).filter(User.email == ADMIN_EMAIL).first()
        if existing:
            print(f"[seed_admin] already present: {ADMIN_EMAIL} (role={existing.role})")
            return
        db.add(User(
            user_name="goyo_admin",
            email=ADMIN_EMAIL,
            password=get_password_hash(ADMIN_PW),
            role="Admin",
            status="Active",
            joined="2026",
        ))
        db.commit()
        # The password is deliberately not printed. This runs against
        # production databases, and stdout ends up in container logs.
        print(f"[seed_admin] created {ADMIN_EMAIL}; it signs in with an emailed "
              f"code (request-code), not a password")
    finally:
        db.close()


if __name__ == "__main__":
    seed_admin()
