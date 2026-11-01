"""Audit rows an outsider can cause are held to one a minute per source.

Security audit 2026-10-31, finding 9. AccessGuardMiddleware wrote an
`admin_auth_denied` row for EVERY refused /api/admin request, and /api/admin had no
rate limit, so a request loop grew the table without bound and buried the real
security events in noise. The write is synchronous, on the event loop, to a remote
database, so a flood of requests carrying no token at all cost one database round
trip each. request-code did the same for a locked address (`admin_code_throttled`).

Now such a row is written once a minute per source; the ones held back are counted
and reported on the next row; and one action's rows are capped across all sources
together, so rotating addresses does not get round it.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys
import time

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_audit_flood.db")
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

ADMIN = "owner@example.com"
_ACTIONS = ("admin_auth_denied", "admin_code_throttled", "flood_probe")


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _wipe():
    main.AccessGuardMiddleware._auth_hits.clear()
    main._TOKEN_VERSIONS.clear()
    getattr(main, "_CODE_FAILURES", {}).clear()
    db = main.SessionLocal()
    db.query(main.User).delete()
    db.query(main.LoginCode).delete()
    db.query(main.AuditLog).filter(main.AuditLog.action.in_(_ACTIONS)).delete(
        synchronize_session=False)
    db.commit()
    db.close()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    yield
    _wipe()          # the CI run shares one database across files: leave no rows behind


def _rows(action):
    db = main.SessionLocal()
    try:
        return (db.query(main.AuditLog).filter(main.AuditLog.action == action)
                .order_by(main.AuditLog.id).all())
    finally:
        db.close()


def _admin():
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name="owner_admin", email=ADMIN, password="x",
                         role="Admin", status="Active", joined="2026-01-01"))
        db.commit()
    finally:
        db.close()


# -- the admin gate ------------------------------------------------------------

def test_a_flood_of_unauthenticated_admin_requests_writes_one_row_a_minute():
    for _ in range(40):
        assert client.get("/api/admin/stats").status_code == 401
    assert len(_rows("admin_auth_denied")) == 1


def test_the_next_minute_records_what_was_held_back():
    for _ in range(40):
        client.get("/api/admin/stats")
    key = next(k for k in main._AUDIT_SEEN if k[0] == "admin_auth_denied")
    main._AUDIT_SEEN[key][0] -= 61           # a minute and a bit later
    client.get("/api/admin/stats")
    rows = _rows("admin_auth_denied")
    assert len(rows) == 2
    assert "39 more" in (rows[-1].detail or "")


def test_the_first_refusal_is_still_recorded_with_who_and_why():
    _admin()
    token = main.create_session_token(ADMIN)             # valid, not code-signed
    r = client.get("/api/admin/stats",
                   headers={"Authorization": f"Bearer {token}"})
    assert r.status_code == 401
    rows = _rows("admin_auth_denied")
    assert len(rows) == 1 and rows[0].actor == ADMIN
    assert "emailed code" in (rows[0].detail or "")


# -- a locked address ----------------------------------------------------------

def test_a_locked_address_writes_one_throttled_row_a_minute():
    _admin()
    main._CODE_FAILURES[ADMIN] = [time.time()] * main._CODE_MAX_FAILURES
    for _ in range(12):
        assert client.post("/api/auth/request-code",
                           json={"email": ADMIN}).status_code == 200
    assert len(_rows("admin_code_throttled")) == 1


# -- the helper itself ---------------------------------------------------------

def test_each_source_gets_its_own_row_and_a_repeat_is_held_back():
    assert main._audit_limited("ip:1.1.1.1", "a", "flood_probe") is True
    assert main._audit_limited("ip:2.2.2.2", "a", "flood_probe") is True
    assert main._audit_limited("ip:1.1.1.1", "a", "flood_probe") is False
    assert len(_rows("flood_probe")) == 2


def test_one_actions_rows_are_capped_across_all_sources():
    for i in range(main._AUDIT_GLOBAL_MAX * 2):
        main._audit_limited(f"ip:10.0.0.{i}", "a", "flood_probe")
    assert len(_rows("flood_probe")) == main._AUDIT_GLOBAL_MAX


def test_the_cap_reports_what_it_held_back_when_the_window_turns():
    for i in range(main._AUDIT_GLOBAL_MAX + 5):
        main._audit_limited(f"ip:10.0.1.{i}", "a", "flood_probe")
    main._AUDIT_TOTAL["flood_probe"][0] -= 61
    assert main._audit_limited("ip:10.0.2.1", "a", "flood_probe") is True
    assert "5 more" in (_rows("flood_probe")[-1].detail or "")


def test_a_held_back_count_survives_a_window_in_which_no_row_was_written():
    cap = main._AUDIT_GLOBAL_MAX
    for i in range(cap):                                  # the cap is used up...
        main._audit_limited(f"ip:10.0.1.{i}", "a", "flood_probe")
    for i in range(5):                                    # ...and five more are held back
        main._audit_limited(f"ip:10.0.2.{i}", "a", "flood_probe")
    main._AUDIT_TOTAL["flood_probe"][0] -= 61             # the next window opens
    # Its only caller is a source that already has a row this minute: no row is written.
    assert main._audit_limited("ip:10.0.1.0", "a", "flood_probe") is False
    main._AUDIT_TOTAL["flood_probe"][0] -= 61             # and the one after it
    assert main._audit_limited("ip:10.0.3.1", "a", "flood_probe") is True
    assert "5 more" in (_rows("flood_probe")[-1].detail or "")


# -- the admin gate, in more detail ----------------------------------------------

def test_a_whole_ipv6_64_is_one_source():
    for host in ("2001:db8:0:1::1", "2001:db8:0:1::2", "2001:db8:0:1:aaaa::3"):
        c = TestClient(main.app, client=(host, 40000))
        for _ in range(5):
            assert c.get("/api/admin/stats").status_code == 401
    assert len(_rows("admin_auth_denied")) == 1
    # ...while the next /64 is somebody else and is recorded.
    TestClient(main.app, client=("2001:db8:0:2::1", 40000)).get("/api/admin/stats")
    assert len(_rows("admin_auth_denied")) == 2


def test_the_held_back_count_is_added_to_the_reason_not_put_in_its_place():
    _admin()
    headers = {"Authorization": f"Bearer {main.create_session_token(ADMIN)}"}
    for _ in range(3):
        assert client.get("/api/admin/stats", headers=headers).status_code == 401
    key = next(k for k in main._AUDIT_SEEN if k[0] == "admin_auth_denied")
    main._AUDIT_SEEN[key][0] -= 61
    client.get("/api/admin/stats", headers=headers)
    detail = _rows("admin_auth_denied")[-1].detail or ""
    assert "emailed code" in detail and "2 more" in detail
