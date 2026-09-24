"""The in-app feedback endpoint (`POST /api/app/feedback`).

Feedback is accepted from testers who never sign in, so the endpoint is open
-- which makes two things worth pinning down here. The account a piece of
feedback belongs to must come from a verified session token and never from
the body, or anyone could file feedback under someone else's address. And an
open endpoint must be rate-limited per IP, or it is a free write to our
database.

Same database hazard as test_place_hours_api.py: other modules import `main`
bare, so a full-suite run must set GOYO_DATABASE_URL in the shell before
pytest starts. The guard below only protects a solo run of this file.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_feedback.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

_TESTER_EMAIL = "feedback_tester@test.com"


def teardown_module(module):
    """Only ever removes the scratch path this file invented."""
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── Fixtures/helpers ─────────────────────────────────────────────────────────

@pytest.fixture(autouse=True)
def _fresh_rate_limit():
    """Each test starts with an unspent per-IP allowance; the limiter is
    module state and would otherwise leak between tests."""
    main._FEEDBACK_HITS.clear()
    yield
    main._FEEDBACK_HITS.clear()


def _ensure_tester() -> str:
    """Idempotently create the one account the signed-in test uses."""
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(main.User.email == _TESTER_EMAIL).first():
            db.add(main.User(user_name="feedback_tester", email=_TESTER_EMAIL,
                             role="User", status="Active"))
            db.commit()
    finally:
        db.close()
    return _TESTER_EMAIL


def _body(**overrides) -> dict:
    body = {"kind": "bug", "text": "The map froze after I zoomed out",
            "screen": "explore", "install_id": "install-abc",
            "app_version": "1.0.0+39", "platform": "android",
            "os_version": "14", "device_model": "Pixel 8"}
    body.update(overrides)
    return body


def _row(feedback_id: int):
    db = main.SessionLocal()
    try:
        return db.query(main.AppFeedback).filter(
            main.AppFeedback.id == feedback_id).first()
    finally:
        db.close()


# ── Tests ────────────────────────────────────────────────────────────────────

def test_guest_feedback_is_stored_without_an_account():
    res = client.post("/api/app/feedback", json=_body())
    assert res.status_code == 200, res.text
    assert res.json()["status"] == "received"
    row = _row(res.json()["id"])
    assert row is not None
    assert row.user_email is None
    assert row.kind == "bug"
    assert row.text == "The map froze after I zoomed out"
    assert row.screen == "explore"
    assert row.install_id == "install-abc"
    assert row.app_version == "1.0.0+39"
    assert row.platform == "android"
    assert row.os_version == "14"
    assert row.device_model == "Pixel 8"
    assert row.status == "New"
    assert row.created_at


def test_signed_in_feedback_carries_the_token_email():
    token = main.create_session_token(_ensure_tester())
    res = client.post("/api/app/feedback", json=_body(kind="idea"),
                      headers={"Authorization": f"Bearer {token}"})
    assert res.status_code == 200, res.text
    assert _row(res.json()["id"]).user_email == _TESTER_EMAIL


def test_an_email_in_the_body_is_never_trusted():
    res = client.post("/api/app/feedback",
                      json=_body(email="victim@x.com"))
    assert res.status_code == 200, res.text
    assert _row(res.json()["id"]).user_email is None


def test_empty_feedback_is_rejected():
    res = client.post("/api/app/feedback", json=_body(text="   \n\t  "))
    assert res.status_code == 400


def test_unknown_kind_becomes_other():
    res = client.post("/api/app/feedback", json=_body(kind="rant"))
    assert res.status_code == 200, res.text
    assert _row(res.json()["id"]).kind == "other"


def test_feedback_is_rate_limited_per_ip():
    for _ in range(5):
        assert client.post("/api/app/feedback",
                           json=_body()).status_code == 200
    res = client.post("/api/app/feedback", json=_body())
    assert res.status_code == 429
