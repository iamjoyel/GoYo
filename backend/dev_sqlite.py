"""Run the backend locally against a throwaway SQLite database.

Use this, not `python main.py`, for local development.

`backend/.env` holds REAL production credentials on a developer machine -- the
Supabase pooler, the R2 bucket, the Resend key -- and `main.py` calls
`load_dotenv()`. So `python main.py` is NOT a local sandbox: it opens real
connections against the live database (a pool capped at 15 clients, shared with
the deployed backend) and any image upload writes into the live media bucket.
That has already cost one round of production pollution; see the comment at the
top of test_app_security.py.

`load_dotenv()` never overrides a variable that is already set, so every
dangerous value is overridden here BEFORE `main` is imported. Two assertions
then refuse to start if either override failed to take.

    venv/Scripts/python.exe dev_sqlite.py

The database is `backend/dev_local.db` (gitignored). Delete it for a clean
slate; it is rebuilt and re-seeded on the next run. An admin account
(admin@goyo.com) is seeded via seed_admin.py. Admins sign in with an emailed
code, never a password; with no mail provider the code is printed in this console.
Override the port with GOYO_DEV_PORT.
"""
import os
import sys

BACKEND = os.path.dirname(os.path.abspath(__file__))
DB_PATH = os.path.join(BACKEND, "dev_local.db").replace("\\", "/")

# --- Production isolation. All of this must happen before `import main`. ---
os.environ["GOYO_DATABASE_URL"] = f"sqlite:///{DB_PATH}"
# Not optional: with these populated, save_upload_image writes to the live
# bucket. Blanking them sends uploads to the local uploads/ directory instead.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID", "GOYO_R2_SECRET_ACCESS_KEY",
            "GOYO_R2_BUCKET", "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""
os.environ["GOYO_RESEND_API_KEY"] = ""      # no real email leaves this machine
os.environ["GOYO_SEED_SAMPLE"] = "0"
os.environ["WEB_CONCURRENCY"] = "1"
# Production serves no /docs (QA B-01); a machine you are developing against
# is exactly where they are worth having.
os.environ["GOYO_PUBLIC_DOCS"] = "1"
# Dev-only secrets, so a local token is never valid against production and
# vice versa. Deliberately not read from .env.
os.environ["GOYO_JWT_SECRET"] = "dev-local-only-not-a-real-secret"
os.environ["GOYO_COIN_SECRET"] = "dev-local-only-not-a-real-coin-secret"
# The public development CA for Nearby certificates (nearby_ca.py): a local
# server can register phones without production's seeds, and nothing it
# signs is trusted by a release build.
os.environ["GOYO_NEARBY_DEV_CA"] = "1"
os.environ.pop("GOYO_NEARBY_CA_SEED", None)
os.environ.pop("GOYO_NEARBY_POP_SEED", None)

sys.path.insert(0, BACKEND)
os.chdir(BACKEND)

import main  # noqa: E402

# Belt and braces: if either override silently failed, stop here rather than
# discovering it by writing to production.
if "sqlite" not in os.getenv("GOYO_DATABASE_URL", ""):
    raise SystemExit("refusing to start: GOYO_DATABASE_URL is not a local SQLite file")
if main._USE_R2:
    raise SystemExit("refusing to start: R2 is enabled and would write to the live bucket")

from seed_admin import seed_admin  # noqa: E402

if __name__ == "__main__":
    import uvicorn

    seed_admin()
    port = int(os.getenv("GOYO_DEV_PORT", "8000"))
    print(f"[dev] database : {DB_PATH}")
    print(f"[dev] R2 uploads: disabled (local uploads/ directory)")
    print(f"[dev] listening : http://127.0.0.1:{port}")
    uvicorn.run(main.app, host="127.0.0.1", port=port)
