"""Photo reports as cases (design: .claude/workflow/case-support/design.md).

A report is now a case: a public reference, a status, a priority, an
assignee, a timeline, internal notes, and a support conversation with each
party. These tests pin the data model, the report route, and the admin case
routes. The privacy rules (what a traveller's API may never carry) are in
test_support_conversations.py.
"""
import io
import json
import os
import re
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_cases.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _var in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
             "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
             "GOYO_R2_PUBLIC_BASE", "GOYO_CF_ZONE_ID", "GOYO_CF_PURGE_TOKEN",
             "GOYO_RESEND_API_KEY"):
    os.environ[_var] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from PIL import Image  # noqa: E402

client = TestClient(main.app)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── the data model ───────────────────────────────────────────────────────────

def _db():
    return main.SessionLocal()


def test_the_new_tables_exist_with_every_declared_column():
    from sqlalchemy import inspect
    insp = inspect(main.engine)
    for model in (main.ReportCategory, main.SupportConversation,
                  main.CaseFile, main.CaseEvent, main.InternalNote,
                  main.SupportIdentity):
        actual = {c["name"] for c in insp.get_columns(model.__tablename__)}
        declared = {c.name for c in model.__table__.columns}
        assert declared <= actual, (model.__tablename__, declared - actual)


@pytest.mark.parametrize("table,column", [
    ("photo_reports", c) for c in (
        "case_ref", "description", "client_ref", "owner_id", "status",
        "priority", "assignee_email", "duplicate_of", "updated_at",
        "solved_at")] + [
    ("support_messages", c) for c in (
        "conversation_id", "identity", "author_email", "kind")])
def test_columns_on_existing_tables_are_registered_and_present(table, column):
    from sqlalchemy import inspect
    registered = {(t, c) for t, c, _s, _p in main._ADDITIVE_COLUMNS}
    assert (table, column) in registered
    assert column in {c["name"] for c in
                      inspect(main.engine).get_columns(table)}


def test_moderation_actions_gain_a_case_id():
    from sqlalchemy import inspect
    registered = {(t, c) for t, c, _s, _p in main._LATE_ADDITIVE_COLUMNS}
    assert ("moderation_actions", "case_id") in registered
    assert "case_id" in {c["name"] for c in
                         inspect(main.engine).get_columns("moderation_actions")}


def test_a_database_from_before_cases_is_upgraded_in_place(tmp_path):
    # The deploy: tables as production has them, then the real migration.
    from sqlalchemy import create_engine, inspect, text
    eng = create_engine(f"sqlite:///{tmp_path / 'old.db'}")
    try:
        with eng.connect() as conn:
            conn.execute(text(
                "CREATE TABLE photo_reports (id INTEGER PRIMARY KEY, "
                "photo_id INTEGER, reporter_id INTEGER, reason VARCHAR, "
                "created_at VARCHAR, closed_at VARCHAR, settled_at VARCHAR)"))
            conn.execute(text(
                "CREATE TABLE support_messages (id INTEGER PRIMARY KEY, "
                "user_email VARCHAR, sender VARCHAR, text TEXT, "
                "created_at VARCHAR, read BOOLEAN)"))
            conn.execute(text(
                "CREATE TABLE moderation_actions (id INTEGER PRIMARY KEY, "
                "subject_email VARCHAR, kind VARCHAR)"))
            conn.execute(text("INSERT INTO photo_reports (reporter_id, reason) "
                              "VALUES (1, 'spam'), (2, 'spam')"))
            conn.commit()
            main._run_additive_migrations(conn, True)
            main._apply_additive_columns(conn, True, main._LATE_ADDITIVE_COLUMNS)
        insp = inspect(eng)
        have = {t: {c["name"] for c in insp.get_columns(t)}
                for t in ("photo_reports", "support_messages",
                          "moderation_actions")}
        assert {"case_ref", "status", "priority", "owner_id",
                "solved_at"} <= have["photo_reports"]
        assert {"conversation_id", "identity", "author_email",
                "kind"} <= have["support_messages"]
        assert "case_id" in have["moderation_actions"]
        # Old reports have no reference and live side by side; a reference
        # used twice is refused.
        with eng.connect() as conn:
            conn.execute(text(
                "UPDATE photo_reports SET case_ref = 'GY-AAAAAA' WHERE id = 1"))
            conn.commit()
            with pytest.raises(Exception):
                conn.execute(text(
                    "UPDATE photo_reports SET case_ref = 'GY-AAAAAA' "
                    "WHERE id = 2"))
    finally:
        eng.dispose()


def test_the_six_categories_are_seeded_with_their_old_keys():
    db = _db()
    try:
        cats = {c.key: c for c in db.query(main.ReportCategory)}
    finally:
        db.close()
    assert list(main.PHOTO_REPORT_REASONS) == [
        "wrong_place", "poor_quality", "explicit", "hate_violence", "spam",
        "legal"]
    for key, label in main.PHOTO_REPORT_REASONS.items():
        assert cats[key].label == label
        assert cats[key].enabled
    assert {k for k, c in cats.items() if c.hides_photo} == set(
        main.PHOTO_REPORT_HIDING_REASONS)
    assert cats["explicit"].default_priority == "High"
    assert cats["hate_violence"].default_priority == "High"
    assert cats["wrong_place"].default_priority == "Normal"
    order = sorted(cats.values(), key=lambda c: c.sort_order)
    assert [c.key for c in order][:6] == list(main.PHOTO_REPORT_REASONS)


def test_seeding_again_keeps_an_admins_edits():
    db = _db()
    try:
        cat = db.get(main.ReportCategory, "spam")
        cat.label = "Spam or advertising"
        cat.enabled = False
        db.commit()
        main.seed_case_defaults(db)
        db.expire_all()
        cat = db.get(main.ReportCategory, "spam")
        assert cat.label == "Spam or advertising"
        assert cat.enabled is False
        assert db.query(main.ReportCategory).count() == 6
        cat.label = "Spam"
        cat.enabled = True
        db.commit()
    finally:
        db.close()


def test_the_two_sender_names_are_seeded_and_support_is_the_default():
    db = _db()
    try:
        ids = {i.key: i for i in db.query(main.SupportIdentity)}
    finally:
        db.close()
    assert ids["goyo_support"].display_name == "GoYo Chat Support"
    assert ids["goyo_team"].display_name == "GoYo Team"
    assert ids["goyo_support"].is_default and not ids["goyo_team"].is_default
    assert all(i.enabled for i in ids.values())


def test_a_case_reference_looks_like_one_and_is_unique():
    db = _db()
    try:
        refs = {main._new_case_ref(db) for _ in range(200)}
    finally:
        db.close()
    assert len(refs) == 200
    for ref in refs:
        assert re.fullmatch(r"GY-[0-9A-HJKMNP-TV-Z]{6}", ref), ref


def test_an_opaque_ref_carries_no_number():
    refs = {main._opaque_ref() for _ in range(100)}
    assert len(refs) == 100
    for ref in refs:
        assert re.fullmatch(r"[A-Za-z0-9_-]{16,40}", ref)


def test_a_report_from_before_cases_reads_as_new_or_resolved():
    db = _db()
    try:
        u = main.User(user_name="cases_legacy", email="cases_legacy@x.com",
                      password="x", role="User", status="Active",
                      joined="2026-01-01")
        db.add(u)
        db.flush()
        open_ = main.PhotoReport(place_name="Old", reporter_id=u.id,
                                 reason="spam", created_at="2026-11-01")
        settled = main.PhotoReport(place_name="Old", reporter_id=u.id,
                                   reason="spam", created_at="2026-11-01",
                                   settled_at="2026-11-02")
        closed = main.PhotoReport(place_name="Old", reporter_id=u.id,
                                  reason="spam", created_at="2026-11-01",
                                  closed_at="2026-11-02", outcome="kept")
        db.add_all([open_, settled, closed])
        db.flush()
        got = dict(db.query(main.PhotoReport.id, main._case_status_expr())
                   .filter(main.PhotoReport.reporter_id == u.id).all())
        assert got[open_.id] == "New"
        assert got[settled.id] == "Resolved"
        assert got[closed.id] == "Resolved"
        pri = dict(db.query(main.PhotoReport.id, main._case_priority_expr())
                   .filter(main.PhotoReport.reporter_id == u.id).all())
        assert set(pri.values()) == {"Normal"}
    finally:
        db.rollback()
        db.close()


def test_new_address_columns_are_classified():
    kinds = {(m.__tablename__, c): k for m, c, k in main.ACCOUNT_EMAIL_COLUMNS}
    assert kinds[("photo_reports", "assignee_email")] == "MOVED"
    assert kinds[("support_conversations", "assignee_email")] == "MOVED"
    assert kinds[("support_messages", "author_email")] == "HISTORY"
    assert kinds[("case_events", "actor")] == "HISTORY"
    assert kinds[("internal_notes", "author_email")] == "HISTORY"
