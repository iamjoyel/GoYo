"""Request bodies are turned away before anything parses them when the API would
never take them.

Security audit 2026-10-31, finding 5 (unauthenticated request-body DoS):

  * Starlette 1.0.0 ignores max_fields / max_part_size for
    application/x-www-form-urlencoded (GHSA-82w8-qh3p-5jfq). FastAPI parses a
    Form/File body BEFORE the route's require_self runs, so profile-image, photos
    and voice were open to anyone: one anonymous body of about a million tiny
    fields blocks the event loop for seconds. No route takes a urlencoded body
    (uploads are multipart, everything else is JSON).
  * Nothing capped a body's size. SanitizationMiddleware's 2 MB JSON check only ran
    after `await request.body()` had read a chunked body in full, and multipart
    uploads were unbounded.

RequestBodyGuard is the app-side half. The Caddyfile's request_body is the other,
and it only takes effect once Caddy is restarted; the guard needs no restart.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import asyncio
import io
import json
import os
import sys

import httpx
import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_request_body_guard.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
# These tests upload an image, and main.py calls load_dotenv(): on a developer
# machine backend/.env holds real R2 keys. See test_app_security.py.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from PIL import Image  # noqa: E402

client = TestClient(main.app)

# Looked up by name so the file still loads, and fails on behaviour, before the
# guard exists.
CAP = getattr(main, "MAX_REQUEST_BODY_BYTES", 9 * 1024 * 1024)
OWNER = "uploader@example.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _clean():
    db = main.SessionLocal()
    db.query(main.User).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()
    main._FEEDBACK_HITS.clear()
    yield
    main._FEEDBACK_HITS.clear()


def _png_bytes():
    buf = io.BytesIO()
    Image.new("RGB", (8, 8), (180, 40, 40)).save(buf, "PNG")
    return buf.getvalue()


def _auth(email):
    return {"Authorization": f"Bearer {main.create_session_token(email)}"}


# -- the real app, through its whole middleware stack -------------------------

@pytest.mark.parametrize("path", [
    "/api/app/user/profile-image",
    "/api/app/places/1/photos",
    "/api/connect/voice",
    "/api/app/feedback",
])
def test_a_urlencoded_body_is_refused_before_any_route_parses_it(path):
    r = client.post(path, data={"email": "someone@example.com", "text": "x"})
    assert r.status_code == 415, r.text


def test_an_oversize_upload_is_refused_before_auth_or_parsing():
    # No token: the route would answer 401, but only AFTER FastAPI had parsed
    # (and spooled to disk) the whole body.
    big = b"\0" * (CAP + 1024)
    r = client.post("/api/app/user/profile-image",
                    data={"email": "someone@example.com"},
                    files={"file": ("big.png", big, "image/png")})
    assert r.status_code == 413, r.text


def test_a_declared_oversize_length_is_refused_without_reading_the_body():
    r = client.post("/api/app/user/profile-image", content=b"x",
                    headers={"content-type": "multipart/form-data; boundary=b",
                             "content-length": str(CAP + 1)})
    assert r.status_code == 413, r.text


def test_a_chunked_body_with_no_length_is_cut_off_at_the_cap():
    # A WELL-FORMED multipart body whose file part never ends: garbage would be
    # rejected by the parser on its first bytes and prove nothing about the cap.
    head = (b'--zzz\r\nContent-Disposition: form-data; name="email"\r\n\r\n'
            b'someone@example.com\r\n'
            b'--zzz\r\nContent-Disposition: form-data; name="file"; '
            b'filename="big.png"\r\nContent-Type: image/png\r\n\r\n')
    tail = b"\r\n--zzz--\r\n"
    chunk = b"\0" * (256 * 1024)
    streamed = {"bytes": 0}

    async def body():
        streamed["bytes"] += len(head)
        yield head
        for _ in range(CAP // len(chunk) + 8):      # well past the cap
            streamed["bytes"] += len(chunk)
            yield chunk
        yield tail

    async def go():
        transport = httpx.ASGITransport(app=main.app)
        async with httpx.AsyncClient(transport=transport,
                                     base_url="http://test") as c:
            return await c.post(
                "/api/app/user/profile-image", content=body(),
                headers={"content-type": "multipart/form-data; boundary=zzz"})

    r = asyncio.run(go())
    assert r.status_code == 413, r.text
    assert streamed["bytes"] <= CAP + 2 * len(chunk), \
        "the guard must stop reading at the cap, not drain the stream"


@pytest.mark.parametrize("method", ["PUT", "PATCH", "DELETE"])
def test_a_urlencoded_body_is_refused_on_every_method_that_carries_one(method):
    r = client.request(method, "/api/app/feedback", data={"text": "x"})
    assert r.status_code == 415, r.text


def test_a_chunked_json_body_is_cut_off_at_the_json_cap_not_the_upload_cap():
    # SanitizationMiddleware's 2 MB JSON check runs only after it has buffered the
    # body, so the guard must stop a JSON stream at 2 MB rather than at 9.
    json_cap = getattr(main, "MAX_JSON_BODY_BYTES", 2 * 1024 * 1024)
    chunk = b" " * (256 * 1024)
    streamed = {"bytes": 0}

    async def body():
        yield b'{"text": "'
        for _ in range(json_cap // len(chunk) + 8):
            streamed["bytes"] += len(chunk)
            yield chunk

    async def go():
        transport = httpx.ASGITransport(app=main.app)
        async with httpx.AsyncClient(transport=transport,
                                     base_url="http://test") as c:
            return await c.post("/api/app/feedback", content=body(),
                                headers={"content-type": "application/json"})

    r = asyncio.run(go())
    assert r.status_code == 413, r.text
    assert streamed["bytes"] <= json_cap + 2 * len(chunk), \
        "JSON must be cut off at the JSON cap, not buffered up to the upload cap"


def test_a_body_less_post_with_a_form_content_type_still_works():
    # Browsers send this for an axios POST with no data; logout reads no body.
    r = client.post("/api/auth/logout", content=b"",
                    headers={"content-type": "application/x-www-form-urlencoded"})
    assert r.status_code == 200, r.text


def test_normal_json_and_small_uploads_still_go_through():
    r = client.post("/api/app/feedback", json={"kind": "idea", "text": "works"})
    assert r.status_code == 200, r.text

    db = main.SessionLocal()
    db.add(main.User(user_name="uploader", email=OWNER, password="x", role="User",
                     status="Active", joined="2026-01-01"))
    db.commit()
    db.close()
    r = client.post("/api/app/user/profile-image", headers=_auth(OWNER),
                    data={"email": OWNER},
                    files={"file": ("a.png", _png_bytes(), "image/png")})
    assert r.status_code == 200, r.text


# -- the guard on its own, against a stand-in app -----------------------------

class _Drain:
    """An app that reads its whole body, the way a form parser would."""

    def __init__(self):
        self.calls = 0
        self.read = 0

    async def __call__(self, scope, receive, send):
        self.calls += 1
        while True:
            message = await receive()
            self.read += len(message.get("body", b""))
            if not message.get("more_body"):
                break
        await send({"type": "http.response.start", "status": 204, "headers": []})
        await send({"type": "http.response.body", "body": b""})


def _run(inner, *, method="POST", headers=(), chunks=(b"",), scope_type="http"):
    guard = main.RequestBodyGuard(inner, max_bytes=100)
    sent = []
    pending = [{"type": "http.request", "body": c, "more_body": i < len(chunks) - 1}
               for i, c in enumerate(chunks)]

    async def receive():
        return pending.pop(0) if pending else {"type": "http.disconnect"}

    async def send(message):
        sent.append(message)

    scope = {"type": scope_type, "method": method, "path": "/x",
             "headers": [(k.lower().encode(), v.encode()) for k, v in headers]}
    asyncio.run(guard(scope, receive, send))
    status = next((m["status"] for m in sent
                   if m["type"] == "http.response.start"), None)
    return status, sent


def test_the_guard_leaves_a_normal_request_alone():
    inner = _Drain()
    status, _ = _run(inner, chunks=(b"a" * 30, b"b" * 30, b"c" * 30))
    assert status == 204 and inner.read == 90


def test_the_guard_allows_a_body_of_exactly_the_cap():
    inner = _Drain()
    status, _ = _run(inner, headers=[("content-length", "100")],
                     chunks=(b"a" * 50, b"b" * 50))
    assert status == 204 and inner.read == 100


def test_the_guard_refuses_a_declared_oversize_length_without_calling_the_app():
    inner = _Drain()
    status, sent = _run(inner, headers=[("content-length", "101")],
                        chunks=(b"a" * 10,))
    assert status == 413 and inner.calls == 0
    body = next(m["body"] for m in sent if m["type"] == "http.response.body")
    assert json.loads(body)["detail"]


def test_the_guard_cuts_off_a_stream_that_outgrows_the_cap():
    inner = _Drain()
    status, _ = _run(inner, chunks=(b"a" * 60, b"b" * 60, b"c" * 60))
    assert status == 413
    assert inner.read <= 100, "the chunk that crossed the cap must not reach the app"


def test_the_guard_refuses_urlencoded_whatever_its_case_or_charset():
    inner = _Drain()
    status, _ = _run(inner, headers=[
        ("Content-Type", "Application/X-WWW-Form-Urlencoded; charset=UTF-8"),
        ("Content-Length", "12")], chunks=(b"a=1&b=2&c=33",))
    assert status == 415 and inner.calls == 0


def test_the_guard_refuses_urlencoded_sent_chunked():
    inner = _Drain()
    status, _ = _run(inner, headers=[
        ("content-type", "application/x-www-form-urlencoded"),
        ("transfer-encoding", "chunked")], chunks=(b"a=1",))
    assert status == 415 and inner.calls == 0


def test_the_guard_lets_an_empty_urlencoded_post_through():
    # axios gives every body-less POST this content type with Content-Length: 0
    # (the admin panel has several). There is nothing to parse, so nothing to refuse.
    inner = _Drain()
    status, _ = _run(inner, headers=[
        ("content-type", "application/x-www-form-urlencoded"),
        ("content-length", "0")])
    assert status == 204 and inner.calls == 1


@pytest.mark.parametrize("types", [
    ["application/x-www-form-urlencoded", "text/plain"],
    ["text/plain", "application/x-www-form-urlencoded"],
], ids=["urlencoded-first", "urlencoded-last"])
def test_the_guard_checks_every_copy_of_content_type(types):
    # Starlette reads the FIRST Content-Type; a harmless second one must not hide
    # a urlencoded one, whichever side it sits on.
    inner = _Drain()
    status, _ = _run(inner, headers=[("content-type", t) for t in types]
                     + [("content-length", "3")], chunks=(b"a=1",))
    assert status == 415 and inner.calls == 0


def test_the_guard_checks_every_copy_of_content_length():
    inner = _Drain()
    status, _ = _run(inner, headers=[("content-length", "5"),
                                     ("content-length", "101")],
                     chunks=(b"a" * 5,))
    assert status == 413 and inner.calls == 0


@pytest.mark.parametrize("method", ["GET", "HEAD", "OPTIONS"])
def test_the_guard_ignores_methods_that_carry_no_body(method):
    inner = _Drain()
    status, _ = _run(inner, method=method, headers=[
        ("content-type", "application/x-www-form-urlencoded"),
        ("content-length", "5000")])
    assert status == 204 and inner.calls == 1


def test_the_guard_passes_non_http_scopes_through_untouched():
    seen = []

    async def inner(scope, receive, send):
        seen.append(scope["type"])

    _run(inner, scope_type="websocket")
    assert seen == ["websocket"]
