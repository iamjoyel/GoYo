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


def _ensure_account(email: str) -> str:
    """A users row for `email`: a session for an account with no row is
    refused at the token (test_session_fail_closed.py)."""
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(main.User.email == email).first():
            db.add(main.User(user_name=email.split("@")[0], email=email,
                             role="User", status="Active"))
            db.commit()
    finally:
        db.close()
    return email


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


# ── Admin triage ─────────────────────────────────────────────────────────────

_ADMIN_EMAIL = "feedback_admin@test.com"


def _admin_headers() -> dict:
    """Bearer token of an Active Admin, which is what AccessGuard wants."""
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(main.User.email == _ADMIN_EMAIL).first():
            db.add(main.User(user_name="feedback_admin", email=_ADMIN_EMAIL,
                             role="Admin", status="Active"))
            db.commit()
    finally:
        db.close()
    return {"Authorization": f"Bearer {main.create_session_token(_ADMIN_EMAIL, amr='otp')}"}


def _send(**overrides) -> int:
    res = client.post("/api/app/feedback", json=_body(**overrides))
    assert res.status_code == 200, res.text
    return res.json()["id"]


def test_admin_lists_feedback_newest_first_with_counts():
    first = _send(text="first")
    second = _send(text="second")
    res = client.get("/api/admin/feedback", headers=_admin_headers())
    assert res.status_code == 200, res.text
    body = res.json()
    ids = [i["id"] for i in body["items"]]
    assert ids.index(second) < ids.index(first)
    assert ids == sorted(ids, reverse=True)
    # Every status is present, zeros included, so the dashboard never has to
    # guess whether a missing key means none or not-counted.
    assert set(body["counts"]) == set(main.FEEDBACK_STATUSES)
    assert body["counts"]["New"] >= 2
    item = next(i for i in body["items"] if i["id"] == second)
    assert item["text"] == "second"
    assert item["status"] == "New"
    assert item["from_account"] is False


def test_admin_list_requires_admin():
    assert client.get("/api/admin/feedback").status_code == 401


def test_admin_can_mark_fixed_in_a_version():
    fid = _send()
    res = client.patch(f"/api/admin/feedback/{fid}", headers=_admin_headers(),
                       json={"status": "Fixed", "fixed_in": " 1.0.0+40 ",
                             "admin_note": "zoom clamp"})
    assert res.status_code == 200, res.text
    item = res.json()["item"]
    assert item["status"] == "Fixed"
    assert item["fixed_in"] == "1.0.0+40"
    assert item["admin_note"] == "zoom clamp"
    row = _row(fid)
    assert (row.status, row.fixed_in) == ("Fixed", "1.0.0+40")


def test_an_empty_string_clears_fixed_in_and_the_note():
    """The dashboard clears a field by sending "" -- null means "leave it"."""
    fid = _send()
    client.patch(f"/api/admin/feedback/{fid}", headers=_admin_headers(),
                 json={"fixed_in": "1.0.0+40", "admin_note": "typo"})
    res = client.patch(f"/api/admin/feedback/{fid}", headers=_admin_headers(),
                       json={"fixed_in": "", "admin_note": ""})
    assert res.status_code == 200, res.text
    assert res.json()["item"]["fixed_in"] is None
    assert res.json()["item"]["admin_note"] is None


def test_unknown_status_is_rejected():
    fid = _send()
    res = client.patch(f"/api/admin/feedback/{fid}", headers=_admin_headers(),
                       json={"status": "Shipped-ish"})
    assert res.status_code == 400
    assert _row(fid).status == "New"


def test_patch_missing_id_404():
    res = client.patch("/api/admin/feedback/99999999", headers=_admin_headers(),
                       json={"status": "Planned"})
    assert res.status_code == 404


def test_admin_list_never_exposes_the_email():
    token = main.create_session_token(_ensure_tester())
    res = client.post("/api/app/feedback", json=_body(),
                      headers={"Authorization": f"Bearer {token}"})
    fid = res.json()["id"]
    listing = client.get("/api/admin/feedback", headers=_admin_headers())
    assert listing.status_code == 200, listing.text
    item = next(i for i in listing.json()["items"] if i["id"] == fid)
    assert item["from_account"] is True
    assert _TESTER_EMAIL not in listing.text


def test_feedback_update_is_audited():
    fid = _send()
    res = client.patch(f"/api/admin/feedback/{fid}", headers=_admin_headers(),
                       json={"status": "Planned"})
    assert res.status_code == 200, res.text
    db = main.SessionLocal()
    try:
        assert db.query(main.AuditLog).filter(
            main.AuditLog.action == "feedback_update",
            main.AuditLog.target == str(fid)).count() == 1
    finally:
        db.close()


# ── Account deletion ─────────────────────────────────────────────────────────


def test_purge_anonymises_feedback_but_keeps_its_text():
    email = "feedback_purged@test.com"
    token = main.create_session_token(_ensure_account(email))
    res = client.post("/api/app/feedback", json=_body(text="Keep this bug"),
                      headers={"Authorization": f"Bearer {token}"})
    assert res.status_code == 200, res.text
    fid = res.json()["id"]
    assert _row(fid).user_email == email
    db = main.SessionLocal()
    try:
        main.purge_personal_data(db, email, main._account_id(db, email))
    finally:
        db.close()
    row = _row(fid)
    assert row is not None
    assert row.user_email is None
    assert row.text == "Keep this bug"


def test_purge_strips_contact_details_typed_into_feedback():
    """Anonymising the sender means little if they wrote their address into
    the text -- "email me at ... when it's fixed" is a natural thing to say."""
    email = "feedback_contact@test.com"
    token = main.create_session_token(_ensure_account(email))
    res = client.post(
        "/api/app/feedback",
        json=_body(text="Map froze on 1.0.0+39. Email me at ada@example.com "
                        "or call +44 7700 900123 when fixed"),
        headers={"Authorization": f"Bearer {token}"})
    fid = res.json()["id"]
    db = main.SessionLocal()
    try:
        main.purge_personal_data(db, email, main._account_id(db, email))
    finally:
        db.close()
    text = _row(fid).text
    assert "ada@example.com" not in text
    assert "7700 900123" not in text
    assert "Map froze on 1.0.0+39." in text


def test_purge_deletes_the_support_conversation():
    email = "support_purged@test.com"
    db = main.SessionLocal()
    try:
        db.add(main.SupportMessage(user_email=email, sender="user",
                                   text="Where is my wallet?",
                                   created_at="2026-09-24T10:00:00",
                                   read=False))
        db.commit()
        main.purge_personal_data(db, email, main._account_id(db, email))
        assert db.query(main.SupportMessage).filter(
            main.SupportMessage.user_email == email).count() == 0
    finally:
        db.close()
