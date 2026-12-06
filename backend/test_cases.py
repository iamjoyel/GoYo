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


# ── reporting: a report opens a case ─────────────────────────────────────────

OWNER = "cases_owner@x.com"
REPORTER = "cases_reporter@x.com"
REPORTER2 = "cases_reporter2@x.com"
REPORTER3 = "cases_reporter3@x.com"
_coords = iter(range(1, 10_000))


@pytest.fixture
def world(monkeypatch, tmp_path):
    """A spot, a photo by OWNER, and three would-be reporters."""
    monkeypatch.setattr(main, "PRIVATE_UPLOAD_DIR", str(tmp_path / "private"))
    pushes = []
    monkeypatch.setattr(main, "_push_to_devices",
                        lambda db, who, kind, payload: pushes.append(
                            (list(who), kind, payload)))
    db = _db()
    _clean_cases(db)
    users = {}
    for email in (OWNER, REPORTER, REPORTER2, REPORTER3):
        u = main.User(user_name=email.split("@")[0], email=email,
                      password="x", role="User", status="Active",
                      joined="2026-01-01")
        db.add(u)
        db.flush()
        users[email] = (u.id, u.email_since)
    n = next(_coords)
    place = main.Place(place_name="Cliff Walk", latitude=10.0 + n * 0.01,
                       longitude=20.0 + n * 0.01, description="x", rating=0,
                       num_ratings=0, status="approved", created_at="2026-01-01")
    db.add(place)
    db.flush()
    photo = main.VisitPhoto(user_id=users[OWNER][0], user_email=OWNER,
                            place_id=place.id, image_url="/uploads/p.jpg",
                            created_at="2026-12-01")
    db.add(photo)
    db.commit()
    w = {"place": place.id, "photo": photo.id, "users": users,
         "pushes": pushes}
    db.close()
    main._TOKEN_VERSIONS.clear()
    yield w
    db = _db()
    _clean_cases(db)
    db.close()


def _clean_cases(db):
    ids = [u.id for u in db.query(main.User).filter(
        main.User.email.like("cases_%"))]
    rids = [r.id for r in db.query(main.PhotoReport).filter(
        main.PhotoReport.reporter_id.in_(ids or [-1]))]
    for model, col in ((main.CaseEvent, main.CaseEvent.case_id),
                       (main.CaseFile, main.CaseFile.case_id),
                       (main.SupportConversation,
                        main.SupportConversation.case_id)):
        db.query(model).filter(col.in_(rids or [-1])).delete(
            synchronize_session=False)
    db.query(main.CaseFile).filter(main.CaseFile.uploader_id.in_(
        ids or [-1])).delete(synchronize_session=False)
    # Rows other suites left behind for reports they deleted: SQLite reuses
    # report ids, so one of these would collide with a new case's.
    from sqlalchemy import select
    live = select(main.PhotoReport.id)
    for model in (main.CaseEvent, main.SupportConversation,
                  main.InternalNote):
        db.query(model).filter(model.case_id.isnot(None),
                               ~model.case_id.in_(live)).delete(
            synchronize_session=False)
    db.query(main.SupportMessage).filter(
        main.SupportMessage.user_email.like("cases_%")).delete(
        synchronize_session=False)
    db.query(main.PhotoReport).filter(main.PhotoReport.id.in_(
        rids or [-1])).delete(synchronize_session=False)
    db.query(main.VisitPhoto).filter(main.VisitPhoto.user_id.in_(
        ids or [-1])).delete(synchronize_session=False)
    db.query(main.Place).filter(main.Place.place_name == "Cliff Walk",
                                main.Place.latitude >= 10.0,
                                main.Place.latitude < 11.0).delete(
        synchronize_session=False)
    db.query(main.User).filter(main.User.id.in_(ids or [-1])).delete(
        synchronize_session=False)
    db.commit()


def _h(w, email):
    uid, es = w["users"][email]
    return {"Authorization":
            f"Bearer {main.create_session_token(email, 0, uid=uid, es=es)}"}


def _jpeg():
    buf = io.BytesIO()
    Image.new("RGB", (320, 240), (10, 120, 200)).save(buf, "JPEG")
    return buf.getvalue()


def _token(w, email):
    r = client.post("/api/app/support/files",
                    files={"file": ("e.jpg", _jpeg(), "image/jpeg")},
                    headers=_h(w, email))
    assert r.status_code == 200, r.text
    return r.json()["file_token"]


def _report(w, email=REPORTER, **body):
    body.setdefault("reason", "explicit")
    return client.post(
        f"/api/app/places/{w['place']}/photos/{w['photo']}/report",
        json=body, headers=_h(w, email))


def _case(w, email=REPORTER):
    db = _db()
    try:
        return db.query(main.PhotoReport).filter(
            main.PhotoReport.reporter_id == w["users"][email][0],
            main.PhotoReport.photo_id == w["photo"]).first()
    finally:
        db.close()


def _ints_in(value):
    """Every int anywhere in a JSON value (bools aside)."""
    if isinstance(value, bool):
        return []
    if isinstance(value, int):
        return [value]
    if isinstance(value, dict):
        return [i for v in value.values() for i in _ints_in(v)]
    if isinstance(value, list):
        return [i for v in value for i in _ints_in(v)]
    return []


def test_a_report_with_details_opens_a_case_and_says_only_its_reference(world):
    tokens = [_token(world, REPORTER), _token(world, REPORTER)]
    r = _report(world, description="  Not this spot at all, it is a car park. ",
                file_tokens=tokens, client_ref="app-retry-key-0001")
    assert r.status_code == 200, r.text
    body = r.json()
    assert set(body) == {"status", "case_ref", "conversation_ref",
                         "status_label"}
    assert body["status"] == "reported"
    assert re.fullmatch(r"GY-[0-9A-HJKMNP-TV-Z]{6}", body["case_ref"])
    assert body["status_label"] == "Received"
    assert not _ints_in(body)

    case = _case(world)
    assert case.case_ref == body["case_ref"]
    assert case.owner_id == world["users"][OWNER][0]
    assert case.status == "New" and case.priority == "High"
    assert case.description == "Not this spot at all, it is a car park."
    db = _db()
    try:
        conv = db.query(main.SupportConversation).filter(
            main.SupportConversation.case_id == case.id).one()
        assert conv.party == "reporter" and conv.ref == body["conversation_ref"]
        assert conv.user_id == world["users"][REPORTER][0]
        files = db.query(main.CaseFile).filter(
            main.CaseFile.ref.in_(tokens)).all()
        assert all(f.case_id == case.id and f.conversation_id == conv.id
                   and f.claimed_at for f in files)
        [msg] = db.query(main.SupportMessage).filter(
            main.SupportMessage.conversation_id == conv.id).all()
        assert msg.sender == "support" and msg.identity == "goyo_support"
        assert msg.user_email == REPORTER
        assert case.case_ref in msg.text
        events = [e.event for e in db.query(main.CaseEvent).filter(
            main.CaseEvent.case_id == case.id)]
        assert events == ["created"]
    finally:
        db.close()
    assert world["pushes"] == [], "the reporter is right there: no push"


def test_the_old_one_tap_body_still_opens_a_case(world):
    r = _report(world, reason="wrong_place")
    assert r.status_code == 200, r.text
    assert r.json()["status"] == "reported"
    case = _case(world)
    assert case.case_ref and case.status == "New" and case.priority == "Normal"
    assert case.description is None


def test_a_retry_with_the_same_key_returns_the_same_case(world):
    first = _report(world, client_ref="app-retry-key-0002").json()
    again = _report(world, client_ref="app-retry-key-0002")
    assert again.status_code == 200
    assert again.json() == first
    db = _db()
    try:
        assert db.query(main.PhotoReport).filter(
            main.PhotoReport.photo_id == world["photo"]).count() == 1
        assert db.query(main.SupportMessage).filter(
            main.SupportMessage.user_email == REPORTER).count() == 1
    finally:
        db.close()


def test_reporting_the_same_photo_twice_is_still_a_409(world):
    assert _report(world).status_code == 200
    assert _report(world).status_code == 409
    assert _report(world, client_ref="another-key-00003").status_code == 409


def test_only_an_enabled_category_can_be_reported(world):
    db = _db()
    db.get(main.ReportCategory, "spam").enabled = False
    db.add(main.ReportCategory(key="cases_misleading", label="Misleading",
                               enabled=True, hides_photo=False,
                               default_priority="Low", sort_order=50,
                               created_at="2026-12-06"))
    db.commit()
    db.close()
    try:
        assert _report(world, reason="spam").status_code == 400
        assert _report(world, reason="nonsense").status_code == 400
        r = _report(world, reason="cases_misleading")
        assert r.status_code == 200, r.text
        assert _case(world).priority == "Low"
    finally:
        db = _db()
        db.get(main.ReportCategory, "spam").enabled = True
        db.query(main.ReportCategory).filter(
            main.ReportCategory.key == "cases_misleading").delete()
        db.commit()
        db.close()


def test_evidence_must_be_the_reporters_own_unclaimed_and_at_most_five(world):
    theirs = _token(world, REPORTER2)
    assert _report(world, file_tokens=[theirs]).status_code == 400
    assert _report(world, file_tokens=["no-such-token-000"]).status_code == 400
    six = [_token(world, REPORTER) for _ in range(6)]
    assert _report(world, file_tokens=six).status_code == 400
    assert _case(world) is None, "nothing was opened by a refused report"
    assert _report(world, file_tokens=six[:5]).status_code == 200
    # Claimed now: a second report cannot take them.
    world2 = dict(world)
    r = _report(world2, email=REPORTER3, file_tokens=six[:1])
    assert r.status_code == 400


def test_a_description_is_at_most_1000_characters(world):
    assert _report(world, description="x" * 1001).status_code == 400
    assert _report(world, description="x" * 1000).status_code == 200


def test_a_hidden_photo_cannot_be_reported(world):
    db = _db()
    db.get(main.VisitPhoto, world["photo"]).moderation_status = "hidden"
    db.commit()
    db.close()
    assert _report(world).status_code == 404


def test_what_hides_a_photo_follows_the_admins_categories(world):
    db = _db()
    db.get(main.ReportCategory, "wrong_place").hides_photo = True
    db.commit()
    db.close()
    try:
        for who in (REPORTER, REPORTER2, REPORTER3):
            assert _report(world, email=who,
                           reason="wrong_place").status_code == 200
        db = _db()
        try:
            assert db.get(main.VisitPhoto,
                          world["photo"]).moderation_status == "pending"
            cases = [r.id for r in db.query(main.PhotoReport).filter(
                main.PhotoReport.photo_id == world["photo"])]
            held = db.query(main.CaseEvent).filter(
                main.CaseEvent.case_id.in_(cases),
                main.CaseEvent.event == "photo_held").count()
            assert held == 1
        finally:
            db.close()
    finally:
        db = _db()
        db.get(main.ReportCategory, "wrong_place").hides_photo = False
        db.commit()
        db.close()


def test_the_app_reads_the_enabled_categories_in_order():
    r = client.get("/api/app/report-categories")
    assert r.status_code == 200
    rows = r.json()["categories"]
    assert [c["key"] for c in rows][:6] == list(main.PHOTO_REPORT_REASONS)
    assert all(set(c) == {"key", "label"} for c in rows)
    db = _db()
    db.get(main.ReportCategory, "legal").enabled = False
    db.commit()
    db.close()
    try:
        keys = [c["key"] for c in
                client.get("/api/app/report-categories").json()["categories"]]
        assert "legal" not in keys
    finally:
        db = _db()
        db.get(main.ReportCategory, "legal").enabled = True
        db.commit()
        db.close()
