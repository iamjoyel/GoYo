"""The interactive API docs are closed unless a server asks for them (QA B-01).

`/docs`, `/redoc` and `/openapi.json` all answered 200 to an unauthenticated
caller on api.goyonders.com — 124 routes and every request and response schema,
free reconnaissance — and `/` redirected to them. Nothing depended on keeping
them secret, and nothing in this repo consumes them.

They are off unless `GOYO_PUBLIC_DOCS` says otherwise, so a server started
without that variable, which is how production runs, publishes no schema. The
flag is read once at import; these tests cover the closed server end to end and
the rule that decides it on its own.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file, or a bare import elsewhere in the
suite could aim it at the real database.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_docs_gate.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

# NOT setdefault: main.py calls load_dotenv(), and a developer's backend/.env
# may well switch the docs on. This file is about the server that has not.
os.environ["GOYO_PUBLIC_DOCS"] = ""

# Force LOCAL disk storage, for the reason spelled out in test_app_security.py:
# a real .env here would point the app at the production bucket.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)


@pytest.mark.parametrize("path", ["/docs", "/redoc", "/openapi.json"])
def test_the_schema_is_not_published(path):
    assert client.get(path).status_code == 404, f"{path} is still public"


def test_root_names_the_service_and_points_nowhere():
    res = client.get("/")
    assert res.status_code == 200
    # An uptime check gets a cheap 200; a browser gets no route list.
    assert res.json() == {"service": "GoYo App API"}


@pytest.mark.parametrize("value,expected", [
    (None, False),          # production: nobody set it
    ("", False),
    ("0", False),
    ("false", False),
    ("no", False),
    ("off", False),
    ("1", True),
    ("true", True),
    ("TRUE", True),
    ("yes", True),
    (" 1 ", True),          # a stray space in a compose file is not a refusal
])
def test_the_flag_decides_it(value, expected):
    env = {} if value is None else {"GOYO_PUBLIC_DOCS": value}
    assert main.public_docs_enabled(env) is expected


def test_the_app_was_built_closed():
    # The gate is applied where FastAPI is constructed, not per request.
    assert main.app.docs_url is None
    assert main.app.redoc_url is None
    assert main.app.openapi_url is None
