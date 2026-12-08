"""Nothing may wait for the database on the event loop.

While a check does, no request in that worker can finish and hand its connection
back: with every connection in use the worker froze until the 30-second pool
timeout, and 20 signed-in travellers at once were enough to do it (measured
2026-12-04, .claude/workflow/perf-phase-4/).

Same DB hazard as test_place_hours_api.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import asyncio
import inspect
import os
import sys
import time

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_event_loop.db")
os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import httpx  # noqa: E402
import main  # noqa: E402
import pytest  # noqa: E402
from fastapi import Depends, FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

ADMIN, ME = "admin@loop.test", "me@loop.test"


def teardown_module(module):
    with main.SessionLocal() as db:
        db.query(main.User).filter(main.User.email.in_([ADMIN, ME])).delete()
        db.commit()
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.mark.parametrize("path, email, status", [
    ("/api/admin/users?page=1", ADMIN, 200),
    ("/api/admin/users?page=1", ME, 401),            # and the audit row it writes
    (f"/api/app/users/{ME}/ratings", ME, 200),
    (f"/api/app/users/{ADMIN}/ratings", ME, 401),
])
def test_sign_in_checks_leave_the_event_loop_free(monkeypatch, path, email, status):
    with main.SessionLocal() as db:
        for who, role in ((ADMIN, "Admin"), (ME, "User")):
            if not db.query(main.User).filter(main.User.email == who).first():
                db.add(main.User(user_name=who.split("@")[0] + "_loop", email=who,
                                 role=role, status="Active"))
        db.commit()
    opened = []
    real = main.SessionLocal

    def session():
        try:
            asyncio.get_running_loop()
            opened.append("on the event loop")
        except RuntimeError:
            opened.append("in a thread")
        return real()

    monkeypatch.setattr(main, "SessionLocal", session)
    main._TOKEN_VERSIONS.clear()
    main._AUDIT_SEEN.clear()
    token = main.create_session_token(email, amr="otp")
    r = TestClient(main.app).get(path, headers={"Authorization": f"Bearer {token}"})
    assert r.status_code == status, r.text
    assert set(opened) == {"in a thread"}


def test_no_async_route_takes_a_database_session():
    async_routes = [r.path for r in main.app.routes
                    if inspect.iscoroutinefunction(getattr(r, "endpoint", None))
                    and any(p.default is not p.empty
                            and getattr(p.default, "dependency", None) is main.get_db
                            for p in inspect.signature(r.endpoint).parameters.values())]
    assert async_routes == []
    assert len(main.app.routes) > 100       # or the check above looked at nothing


def test_a_crowd_waiting_for_the_database_leaves_threads_to_finish_in(monkeypatch):
    """A finished route writes its answer in a thread while it still holds its
    connection. When more requests than there are threads waited for a connection in
    those threads, none could finish."""
    monkeypatch.setattr(main.engine.pool, "_timeout", 3)
    app = FastAPI()

    @app.get("/", response_model=dict)
    def read(db=Depends(main.get_db)):
        db.execute(main.text("select 1"))
        time.sleep(0.02)
        return {}

    async def crowd():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app),
                                     base_url="http://t") as client:
            return await asyncio.gather(*[client.get("/") for _ in range(120)])

    assert {r.status_code for r in asyncio.run(crowd())} == {200}
