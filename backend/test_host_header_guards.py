"""The guards decide on the path the router will serve, not one rebuilt from the Host header.

Security audit 2026-10-31, finding 7. AccessGuardMiddleware, OwnershipGuardMiddleware
and SanitizationMiddleware all read `request.url.path`. Starlette builds `request.url`
from the scheme, the HOST HEADER and the path (GHSA-86qp-5c8j-p5mr), so a Host such as
`x#` or `x?` turns that path into an empty string while the router, which matches the
ASGI scope's own path, still serves /api/admin/stats. No admin gate, no ownership
check, no sandbox header on uploads.

Caddy's Go server refuses such Host values and port 8000 is closed from outside, so
nothing reaches the app that way today. These tests reach it directly, the way a
misconfigured proxy or a second listener would.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import io
import logging
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_host_header_guards.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
# main.py calls load_dotenv(); on a developer machine backend/.env holds live R2 keys,
# and one of these tests stores a file. Local disk only.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from PIL import Image  # noqa: E402
from starlette.applications import Starlette  # noqa: E402
from starlette.datastructures import URL  # noqa: E402
from starlette.requests import HTTPConnection  # noqa: E402
from starlette.responses import PlainTextResponse  # noqa: E402
from starlette.routing import Route  # noqa: E402

client = TestClient(main.app)

ADMIN = "owner@example.com"
VICTIM = "victim@example.com"
# What the path reads as under each: empty, empty, a different one, another again.
CRAFTED = ["x#", "x?", "x/not-admin", "evil.example/a#"]


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _starlette_builds_the_url_from_the_host_header(monkeypatch):
    """Starlette 1.0.0 built `request.url` from the Host header; 1.0.1 and later do not,
    so on the version this repo now pins the library alone closes the hole. These tests
    are about OUR guards, which must not depend on that, so the old behaviour is put back
    here: without `_route_path` they fail on whichever Starlette is installed."""
    def poisoned(self):
        host = self.headers.get("host")
        path = self.scope["path"]
        url = f"{self.scope.get('scheme', 'http')}://{host}{path}" if host else path
        query = self.scope.get("query_string", b"")
        if query:
            url += "?" + query.decode()
        return URL(url)

    monkeypatch.setattr(HTTPConnection, "url", property(poisoned))


def _wipe():
    db = main.SessionLocal()
    db.query(main.User).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()
    main._REJECTION_LOGGED.clear()      # one refusal log line per path a minute
    main.AccessGuardMiddleware._auth_hits.clear()


def _uploads_dir():
    try:
        return set(os.listdir("uploads"))
    except FileNotFoundError:
        return set()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    before = _uploads_dir()
    yield
    _wipe()          # the CI run shares one database across files: leave no rows behind
    for name in _uploads_dir() - before:
        try:
            os.remove(os.path.join("uploads", name))
        except OSError:
            pass


def _user(email, role="User"):
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name=email.split("@")[0], email=email, password="x",
                         role=role, status="Active", joined="2026-01-01"))
        db.commit()
    finally:
        db.close()


def _bearer(email, **claims):
    return {"Authorization": f"Bearer {main.create_session_token(email, **claims)}"}


def _stub():
    """The real ownership guard around one owner-scoped route, so the guard alone is
    what answers (the real routes also call require_self, which would hide a bypass)."""
    async def ping(request):
        return PlainTextResponse("ok")

    app = Starlette(routes=[Route("/api/app/user/{email}/ping", ping)])
    app.add_middleware(main.OwnershipGuardMiddleware)
    return TestClient(app)


# -- the admin gate ------------------------------------------------------------

@pytest.mark.parametrize("host", CRAFTED)
def test_a_crafted_host_header_does_not_open_the_admin_api(host):
    r = client.get("/api/admin/stats", headers={"Host": host})
    assert r.status_code == 401, r.text


def test_a_real_admin_is_served_whatever_the_host_says():
    _user(ADMIN, "Admin")
    for host in ("testserver", "x#"):
        r = client.get("/api/admin/stats",
                       headers={**_bearer(ADMIN, amr="otp"), "Host": host})
        assert r.status_code == 200, (host, r.text)


def test_the_auth_rate_limit_cannot_be_dodged_with_a_crafted_host():
    # /api/auth/* allows 15 requests a minute per address. A Host that emptied the path
    # used to skip that branch of the same guard, so the limit never applied.
    limit = main.AccessGuardMiddleware._AUTH_LIMIT
    statuses = [client.post("/api/auth/request-code", json={"email": "nobody@example.com"},
                            headers={"Host": "x#"}).status_code
                for _ in range(limit + 1)]
    assert statuses[-1] == 429, statuses
    assert 429 not in statuses[:-1], statuses


# -- the ownership guard -------------------------------------------------------

@pytest.mark.parametrize("host", ["testserver"] + CRAFTED)
def test_the_ownership_guard_refuses_a_stranger_whatever_the_host_says(host):
    r = _stub().get(f"/api/app/user/{VICTIM}/ping", headers={"Host": host})
    assert r.status_code == 401, r.text


def test_the_ownership_guard_still_lets_the_owner_in():
    _user(VICTIM)
    r = _stub().get(f"/api/app/user/{VICTIM}/ping",
                    headers={**_bearer(VICTIM), "Host": "x#"})
    assert r.status_code == 200, r.text


# -- the uploads sandbox -------------------------------------------------------

def _stored_png():
    buf = io.BytesIO()
    Image.new("RGB", (8, 8), (180, 40, 40)).save(buf, "PNG")

    class _Upload:
        file = io.BytesIO(buf.getvalue())

    return main.save_upload_image(_Upload())


@pytest.mark.parametrize("host", ["testserver"] + CRAFTED)
def test_uploads_keep_their_sandbox_header_whatever_the_host_says(host):
    url = _stored_png()
    r = client.get(url, headers={"Host": host})
    assert r.status_code == 200, r.text
    assert "sandbox" in r.headers.get("content-security-policy", ""), r.headers


# -- the refusal log -----------------------------------------------------------

def test_a_refusal_is_logged_under_the_real_path_not_the_hosts(caplog):
    with caplog.at_level(logging.WARNING, logger="goyo"):
        r = client.get(f"/api/app/user/{VICTIM}/travel-prefs", headers={"Host": "x#"})
    assert r.status_code == 401
    assert any("/api/app/user/{email}/travel-prefs" in rec.getMessage()
               for rec in caplog.records), [rec.getMessage() for rec in caplog.records]
