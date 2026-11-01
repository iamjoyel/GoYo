"""The browser policy admits the dashboard and nothing it does not use.

Security audit 2026-10-31, finding 25. CORS listed the local development origins on every
server, production included, and allowed every method and every header. Bearer tokens made that
harmless in practice (a page on somebody's own localhost cannot read what it has no token for),
but the allowance was wider than anything uses. Local origins are now for a server on SQLite
only, so a server on a managed database admits just GOYO_CORS_ORIGINS, and the methods and
headers are the ones the dashboard sends: GET, POST, PUT, PATCH and DELETE, with Authorization
and Content-Type (the browser's own Accept, Accept-Language and Content-Language are always
allowed).

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_cors_policy.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

SQLITE = "sqlite:///./goyo.db"
POSTGRES = "postgresql+psycopg2://user:pw@host:5432/goyo"
DASHBOARD = "https://admin.example.com"
SITE = "https://www.example.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _origins(database_url, extra=""):
    # By name, so the file loads (and fails on behaviour) before the function exists.
    return getattr(main, "_cors_origins_for")(database_url, extra)


def test_local_origins_are_for_development_only():
    local = _origins(SQLITE)
    for port in (5173, 5174, 5175):
        assert f"http://localhost:{port}" in local
        assert f"http://127.0.0.1:{port}" in local
    deployed = _origins(POSTGRES, f"{DASHBOARD},{SITE}")
    assert deployed == [DASHBOARD, SITE]
    assert not [o for o in deployed if "localhost" in o or "127.0.0.1" in o]


def test_a_server_on_a_managed_database_admits_nothing_unless_told_to():
    assert _origins(POSTGRES) == []
    assert _origins(POSTGRES, "") == []


def test_listed_origins_are_trimmed_and_blanks_dropped():
    assert _origins(POSTGRES, f" {DASHBOARD} , ,{SITE},") == [DASHBOARD, SITE]


def test_a_development_server_still_takes_the_listed_origins_too():
    local = _origins(SQLITE, DASHBOARD)
    assert DASHBOARD in local and "http://localhost:5173" in local


def _preflight(origin, method, headers):
    return client.options("/api/app/places", headers={
        "Origin": origin,
        "Access-Control-Request-Method": method,
        "Access-Control-Request-Headers": headers})


@pytest.mark.parametrize("method", ["GET", "POST", "PUT", "PATCH", "DELETE"])
def test_the_methods_the_dashboard_uses_are_allowed(method):
    r = _preflight("http://localhost:5173", method, "authorization,content-type")
    assert r.status_code == 200, r.text
    assert r.headers["access-control-allow-origin"] == "http://localhost:5173"


def test_the_bearer_token_header_is_allowed():
    r = _preflight("http://localhost:5173", "GET", "authorization")
    assert r.status_code == 200, r.text
    assert "authorization" in r.headers["access-control-allow-headers"].lower()


@pytest.mark.parametrize("method", ["HEAD", "OPTIONS", "TRACE"])
def test_methods_nothing_uses_are_refused(method):
    r = _preflight("http://localhost:5173", method, "authorization")
    assert r.status_code == 400, r.text


def test_headers_nothing_sends_are_refused():
    r = _preflight("http://localhost:5173", "GET", "authorization,x-anything-else")
    assert r.status_code == 400, r.text


def test_an_origin_that_is_not_listed_gets_no_allowance():
    r = _preflight("https://evil.example", "GET", "authorization")
    assert r.status_code == 400, r.text
    assert "access-control-allow-origin" not in r.headers
