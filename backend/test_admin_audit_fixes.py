"""Admin-panel audit fixes A3, A4, A5 and A7 (2026-11-07).

Four routes that accepted input the rest of the admin surface already refuses,
or changed something important without leaving a record. Each test here is the
reproduction from the audit report turned into a guard, so the same gap cannot
reopen quietly:

* **A3** `PUT /deletion-requests/{id}/status` took a bare query string and wrote
  it through unchecked, so a request could be driven into a status no filter
  matches -- gone from the Pending queue and from the dashboard's pending count
  (`main.py:3673`) with nobody told. It does NOT affect real erasure: the purge
  sweep runs off `DeletedAccount`, not this table.
* **A4** `PUT /content/config` rewrites the app home screen every traveller
  sees, with no actor, no audit row and no length cap.
* **A5** `PATCH /safety/reports/{id}` accepted any string as the assignee, while
  the Feedback and Support boards both whitelist against
  `_active_admin_addresses`. The moderation queue was the one that did not.
* **A7** `POST /support/reply` invented a conversation for any address. The
  sibling PATCH already guards exactly this, for the reason written at
  `main.py:5417-5427`.

Same shared-database hazard as test_admin_support.py: other modules import
`main` bare, so a full-suite run needs GOYO_DATABASE_URL set in the shell
before pytest starts. Nothing here asserts a table-wide absolute, and every
test cleans up the rows it made, because CI runs the whole list against one
SQLite file.
"""
import os
import sys

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_audit_fixes.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pytest  # noqa: E402

import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

_ADMIN = "zfix_admin@test.com"
_ADMIN_2 = "zfix_admin_two@test.com"
_OUTSIDER = "zfix_not_an_admin@test.com"


def _user(email, user_name, role="User", status="Active"):
    db = main.SessionLocal()
    try:
        row = db.query(main.User).filter(main.User.email == email).first()
        if row is None:
            db.add(main.User(user_name=user_name, email=email, role=role,
                             status=status))
            db.commit()
    finally:
        db.close()


def _headers():
    """An Active Admin signed in with an emailed code -- what the gate wants."""
    _user(_ADMIN, "zfixadmin", role="Admin")
    return {"Authorization":
            f"Bearer {main.create_session_token(_ADMIN, amr='otp')}"}


def _audit_rows(action):
    db = main.SessionLocal()
    try:
        return (db.query(main.AuditLog)
                  .filter(main.AuditLog.action == action).count())
    finally:
        db.close()


# ── A3 · the deletion-request status vocabulary ──────────────────────────────

@pytest.fixture
def deletion_request():
    db = main.SessionLocal()
    try:
        row = main.DeletionRequest(user_name="zfix", email="zfix_del@test.com",
                                   reason="audit fixture", date="2026-11-07",
                                   status="Pending")
        db.add(row)
        db.commit()
        rid = row.id
    finally:
        db.close()
    yield rid
    db = main.SessionLocal()
    try:
        db.query(main.DeletionRequest).filter(
            main.DeletionRequest.id == rid).delete()
        db.commit()
    finally:
        db.close()


def _status_of(rid):
    db = main.SessionLocal()
    try:
        return db.query(main.DeletionRequest).get(rid).status
    finally:
        db.close()


def test_a3_a_status_outside_the_vocabulary_is_refused(deletion_request):
    """The reproduction from the audit, turned into a guard.

    `?status=NOT_A_REAL_STATUS` returned 200 and stuck, which drops the request
    out of the Pending filter AND out of the dashboard's pending-deletions
    count -- lost from the workflow with nobody told.
    """
    res = client.put(
        f"/api/admin/deletion-requests/{deletion_request}/status",
        params={"status": "NOT_A_REAL_STATUS"}, headers=_headers())
    assert res.status_code == 422, res.text
    assert _status_of(deletion_request) == "Pending", "a refused write landed"


def test_a3_the_three_real_statuses_still_work(deletion_request):
    for status in ("Approved", "Rejected", "Pending"):
        res = client.put(
            f"/api/admin/deletion-requests/{deletion_request}/status",
            params={"status": status}, headers=_headers())
        assert res.status_code == 200, res.text
        assert _status_of(deletion_request) == status


def test_a3_case_is_not_quietly_accepted(deletion_request):
    """"approved" is not "Approved": the dashboard counts an exact string."""
    res = client.put(
        f"/api/admin/deletion-requests/{deletion_request}/status",
        params={"status": "approved"}, headers=_headers())
    assert res.status_code == 422, res.text
    assert _status_of(deletion_request) == "Pending"


# ── A7 · reply must not invent a conversation ────────────────────────────────

def _support_rows(address):
    db = main.SessionLocal()
    try:
        return (db.query(main.SupportMessage)
                  .filter(main.SupportMessage.user_email == address).count(),
                db.query(main.SupportThread)
                  .filter(main.SupportThread.user_email == address).count())
    finally:
        db.close()


def test_a7_replying_to_a_stranger_is_a_404_and_writes_nothing():
    """A typo in the address used to fabricate a whole conversation.

    Both rows matter: the message carries the admin's words and the thread row
    is keyed on the traveller's address, so this wrote a stranger's email into
    two tables at once.
    """
    ghost = "zfix_ghost_nobody@nowhere.invalid"
    res = client.post("/api/admin/support/reply",
                      json={"email": ghost, "text": "audit probe"},
                      headers=_headers())
    assert res.status_code == 404, res.text
    assert _support_rows(ghost) == (0, 0), "a refused reply left rows behind"


def test_a7_replying_to_a_real_conversation_still_works_and_clears_unread():
    """The guard must not break the thing the page actually does."""
    who = "zfix_real_traveller@test.com"
    db = main.SessionLocal()
    try:
        db.add(main.SupportMessage(user_email=who, sender="user",
                                   text="my coins did not arrive",
                                   created_at="2027-02-01T09:00:00",
                                   read=False))
        db.commit()
    finally:
        db.close()

    res = client.post("/api/admin/support/reply",
                      json={"email": who, "text": "looking into it now"},
                      headers=_headers())
    assert res.status_code == 200, res.text

    db = main.SessionLocal()
    try:
        msgs = (db.query(main.SupportMessage)
                  .filter(main.SupportMessage.user_email == who).all())
        assert len(msgs) == 2, "the reply was not stored"
        assert all(m.read for m in msgs if m.sender == "user"), \
            "replying no longer clears the traveller's unread count"
        # Cleanup: this file shares a database with the whole CI list.
        for m in msgs:
            db.delete(m)
        db.query(main.SupportThread).filter(
            main.SupportThread.user_email == who).delete()
        db.commit()
    finally:
        db.close()


def test_a7_a_thread_row_with_no_messages_is_still_repliable():
    """The sibling PATCH's rule exactly: messages OR a row, not messages only.

    A conversation whose messages were purged keeps its thread record, and an
    admin looking at it must still be able to answer.
    """
    who = "zfix_rowonly@test.com"
    db = main.SessionLocal()
    try:
        db.add(main.SupportThread(user_email=who, status="Open"))
        db.commit()
    finally:
        db.close()

    res = client.post("/api/admin/support/reply",
                      json={"email": who, "text": "following up"},
                      headers=_headers())
    assert res.status_code == 200, res.text

    db = main.SessionLocal()
    try:
        db.query(main.SupportMessage).filter(
            main.SupportMessage.user_email == who).delete()
        db.query(main.SupportThread).filter(
            main.SupportThread.user_email == who).delete()
        db.commit()
    finally:
        db.close()


# ── A5 · the moderation queue's assignee ─────────────────────────────────────

@pytest.fixture
def safety_report():
    db = main.SessionLocal()
    try:
        row = main.SafetyReport(
            client_report_id="zfix-probe", source="connect",
            reporter_email="zfix_reporter@test.com",
            reported_email="zfix_reported@test.com",
            reason="harassment", note="audit fixture",
            captured_at="2026-11-07T10:00:00",
            created_at="2026-11-07T10:00:00", status="Open")
        db.add(row)
        db.commit()
        rid = row.id
    finally:
        db.close()
    yield rid
    db = main.SessionLocal()
    try:
        db.query(main.SafetyReport).filter(
            main.SafetyReport.id == rid).delete()
        db.commit()
    finally:
        db.close()


def test_a5_free_text_cannot_be_assigned_a_safety_report(safety_report):
    """Feedback and Support both refuse this; the moderation queue did not.

    A report handed to someone who cannot sign in looks owned while nobody
    owns it -- the reason written into the Support route's own comment.
    """
    res = client.patch(f"/api/admin/safety/reports/{safety_report}",
                       json={"assigned_to": "whoever picks it up first"},
                       headers=_headers())
    assert res.status_code == 400, res.text
    assert "admin" in res.json()["detail"].lower()


def test_a5_a_non_admin_cannot_be_assigned_a_safety_report(safety_report):
    _user(_OUTSIDER, "zfixoutsider")
    res = client.patch(f"/api/admin/safety/reports/{safety_report}",
                       json={"assigned_to": _OUTSIDER}, headers=_headers())
    assert res.status_code == 400, res.text


def test_a5_a_suspended_admin_cannot_be_assigned_a_safety_report(safety_report):
    suspended = "zfix_suspended_admin@test.com"
    _user(suspended, "zfixsusp", role="Admin", status="Suspended")
    res = client.patch(f"/api/admin/safety/reports/{safety_report}",
                       json={"assigned_to": suspended}, headers=_headers())
    assert res.status_code == 400, res.text


def test_a5_an_active_admin_is_accepted(safety_report):
    _user(_ADMIN_2, "zfixadmin2", role="Admin")
    res = client.patch(f"/api/admin/safety/reports/{safety_report}",
                       json={"assigned_to": _ADMIN_2}, headers=_headers())
    assert res.status_code == 200, res.text
    assert res.json()["report"]["assigned_to"] == _ADMIN_2


def test_a5_an_empty_assignee_still_unassigns(safety_report):
    """Clearing the field has to keep working, or a report cannot be handed back."""
    _user(_ADMIN_2, "zfixadmin2", role="Admin")
    assert client.patch(f"/api/admin/safety/reports/{safety_report}",
                        json={"assigned_to": _ADMIN_2},
                        headers=_headers()).status_code == 200
    res = client.patch(f"/api/admin/safety/reports/{safety_report}",
                       json={"assigned_to": ""}, headers=_headers())
    assert res.status_code == 200, res.text
    assert res.json()["report"]["assigned_to"] in (None, "")


# ── A4 · the home screen every traveller sees ────────────────────────────────

def _config_payload(**over):
    body = {"hero_title": "Explore Kerala", "hero_subtitle": "Find your next trip",
            "categories": ["Beaches", "Hills"], "dest_mode": "manual"}
    body.update(over)
    return body


def test_a4_changing_the_home_screen_writes_an_audit_row():
    """This rewrites what every traveller sees, and left no record of who."""
    before = _audit_rows("content_config_update")
    res = client.put("/api/admin/content/config",
                     json=_config_payload(), headers=_headers())
    assert res.status_code == 200, res.text
    assert _audit_rows("content_config_update") == before + 1, \
        "a change every traveller sees still writes no audit row"


def test_a4_the_audit_row_names_the_actor():
    client.put("/api/admin/content/config", json=_config_payload(),
               headers=_headers())
    db = main.SessionLocal()
    try:
        row = (db.query(main.AuditLog)
                 .filter(main.AuditLog.action == "content_config_update")
                 .order_by(main.AuditLog.id.desc()).first())
        assert row is not None
        assert row.actor == _ADMIN, f"actor was {row.actor!r}"
    finally:
        db.close()


def test_a4_an_absurd_hero_title_is_refused():
    """5,000 characters was accepted and stored verbatim."""
    res = client.put("/api/admin/content/config",
                     json=_config_payload(hero_title="X" * 5000),
                     headers=_headers())
    assert res.status_code == 422, res.text


def test_a4_an_absurd_subtitle_and_category_list_are_refused():
    assert client.put("/api/admin/content/config",
                      json=_config_payload(hero_subtitle="Y" * 5000),
                      headers=_headers()).status_code == 422
    assert client.put("/api/admin/content/config",
                      json=_config_payload(categories=["c"] * 500),
                      headers=_headers()).status_code == 422


def test_a4_an_ordinary_save_is_untouched():
    """The caps sit far above any real value, so normal content still saves."""
    res = client.put("/api/admin/content/config",
                     json=_config_payload(hero_title="Monsoon in Kerala",
                                          hero_subtitle="Seven places to see "
                                                        "before the rain ends"),
                     headers=_headers())
    assert res.status_code == 200, res.text
    got = client.get("/api/admin/content/config", headers=_headers()).json()
    assert got["hero_title"] == "Monsoon in Kerala"


def test_a4_dest_mode_validation_still_works():
    res = client.put("/api/admin/content/config",
                     json=_config_payload(dest_mode="sideways"),
                     headers=_headers())
    assert res.status_code == 400, res.text
