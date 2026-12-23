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
                       (main.InternalNote, main.InternalNote.case_id),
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
    db.query(main.ConnectNotification).filter(
        main.ConnectNotification.user_email.like("cases_%")).delete(
        synchronize_session=False)
    aids = [a.id for a in db.query(main.ModerationAction).filter(
        main.ModerationAction.subject_email.like("cases_%"))]
    db.query(main.ModerationAppeal).filter(main.ModerationAppeal.action_id.in_(
        aids or [-1])).delete(synchronize_session=False)
    db.query(main.ModerationAction).filter(main.ModerationAction.id.in_(
        aids or [-1])).delete(synchronize_session=False)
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


# ── the Moderation Centre: admin case routes ─────────────────────────────────

ADMIN = "cases_admin@x.com"       # admin_role NULL: a Super Admin
MOD = "cases_mod@x.com"
AGENT = "cases_agent@x.com"
RO = "cases_ro@x.com"
REASON = "Your photo at Cliff Walk showed explicit content."


@pytest.fixture
def admins(world):
    db = _db()
    for email, role in ((ADMIN, None), (MOD, "moderator"),
                        (AGENT, "support_agent"), (RO, "read_only")):
        db.add(main.User(user_name=email.split("@")[0], email=email,
                         password="x", role="Admin", status="Active",
                         joined="2026-01-01", admin_role=role))
    db.commit()
    db.close()
    return world


def _ha(email=ADMIN):
    return {"Authorization":
            f"Bearer {main.create_session_token(email, amr='otp')}"}


def _open_case(w, email=REPORTER, **body):
    r = _report(w, email, **body)
    assert r.status_code == 200, r.text
    return _case(w, email)


def _case_by_id(case_id):
    db = _db()
    try:
        return db.get(main.PhotoReport, case_id)
    finally:
        db.close()


def _conv(case_id, party):
    db = _db()
    try:
        return db.query(main.SupportConversation).filter(
            main.SupportConversation.case_id == case_id,
            main.SupportConversation.party == party).first()
    finally:
        db.close()


def _conv_ref(case_id, party):
    conv = _conv(case_id, party)
    return conv.ref if conv is not None else None


def _events(case_id):
    db = _db()
    try:
        return [(e.event, e.from_value, e.to_value, e.note, e.actor)
                for e in db.query(main.CaseEvent)
                .filter(main.CaseEvent.case_id == case_id)
                .order_by(main.CaseEvent.id)]
    finally:
        db.close()


def _app_messages(w, email, ref):
    r = client.get(f"/api/app/support/conversations/{ref}/messages",
                   headers=_h(w, email))
    assert r.status_code == 200, r.text
    return r.json()["messages"]


def _cases(**params):
    r = client.get("/api/admin/cases", params=params, headers=_ha())
    assert r.status_code == 200, r.text
    return r.json()


def _refs(**params):
    return {c["case_ref"] for c in _cases(**params)["cases"]}


def _patch(case_id, who=ADMIN, **body):
    return client.patch(f"/api/admin/cases/{case_id}", json=body,
                        headers=_ha(who))


def _photo_action(case_id, action, who=ADMIN, **body):
    return client.post(f"/api/admin/cases/{case_id}/photo",
                       json={"action": action, **body}, headers=_ha(who))


def _account_action(case_id, who=ADMIN, **body):
    return client.post(f"/api/admin/cases/{case_id}/account-action",
                       json=body, headers=_ha(who))


def _case_message(case_id, who=ADMIN, **body):
    return client.post(f"/api/admin/cases/{case_id}/messages", json=body,
                       headers=_ha(who))


def _photo_status(w):
    db = _db()
    try:
        p = db.get(main.VisitPhoto, w["photo"])
        return p.moderation_status if p is not None else "gone"
    finally:
        db.close()


def _wall(w, email):
    r = client.get(f"/api/app/places/{w['place']}/photos",
                   headers=_h(w, email))
    assert r.status_code == 200, r.text
    return r.json()


def test_the_case_list_finds_cases_and_counts_every_status(admins):
    w = admins
    one = _open_case(w, REPORTER, reason="explicit",
                     file_tokens=[_token(w, REPORTER)])
    two = _open_case(w, REPORTER2, reason="spam")
    r = client.get("/api/admin/cases", params={"q": "Cliff Walk"},
                   headers=_ha(RO))
    assert r.status_code == 200, r.text
    body = r.json()
    rows = {c["case_ref"]: c for c in body["cases"]}
    assert set(rows) >= {one.case_ref, two.case_ref}
    row = rows[one.case_ref]
    assert row["id"] == one.id
    assert row["category_label"] == "Pornography or explicit content"
    assert (row["status"], row["priority"]) == ("New", "High")
    assert row["place_name"] == "Cliff Walk"
    assert row["image_url"] == "/uploads/p.jpg"
    assert (row["reporter_id"], row["reporter_name"]) == (
        w["users"][REPORTER][0], "cases_reporter")
    assert (row["owner_id"], row["owner_name"]) == (
        w["users"][OWNER][0], "cases_owner")
    assert row["evidence"] == 1 and row["unread"] == 0
    assert row["assignee_email"] is None
    assert rows[two.case_ref]["priority"] == "Normal"
    assert set(body["counts"]) == set(main.CASE_STATUSES)
    assert body["counts"]["New"] >= 2
    assert body["page_size"] == 25 and body["total"] >= 2
    for email in (OWNER, REPORTER, REPORTER2):
        assert email not in r.text


def test_the_case_list_filters(admins):
    w = admins
    one = _open_case(w, REPORTER, reason="explicit")
    two = _open_case(w, REPORTER2, reason="spam")
    db = _db()
    try:
        row = db.get(main.PhotoReport, two.id)
        row.assignee_email, row.status = ADMIN, "Under Review"
        db.commit()
    finally:
        db.close()
    ours = {one.case_ref, two.case_ref}
    assert _refs(q=one.case_ref.lower()) == {one.case_ref}
    assert _refs(q="cases_reporter2") & ours == {two.case_ref}
    assert _refs(q=str(w["users"][REPORTER][0])) & ours == {one.case_ref}
    assert _refs(q=str(w["users"][OWNER][0])) & ours == ours
    assert _refs(q="Cliff", status="Under Review") & ours == {two.case_ref}
    assert _refs(q="Cliff", priority="High") & ours == {one.case_ref}
    assert _refs(q="Cliff", category="spam") & ours == {two.case_ref}
    assert _refs(q="Cliff", unassigned=True) & ours == {one.case_ref}
    assert _refs(q="Cliff", mine=True) & ours == {two.case_ref}
    assert _refs(q="Cliff", assignee=ADMIN.upper()) & ours == {two.case_ref}
    day = one.created_at[:10]
    assert _refs(q="Cliff", date_from=day, date_to=day) & ours == ours
    assert _refs(q="Cliff", date_to="2000-01-01") & ours == set()
    for bad in ({"status": "Done"}, {"priority": "Huge"},
                {"date_from": "soon"}, {"date_to": "2026-13-40"}):
        r = client.get("/api/admin/cases", params=bad, headers=_ha())
        assert r.status_code == 400, bad


def test_the_case_list_costs_the_same_however_many_rows(admins):
    from sqlalchemy import event
    w = admins
    _open_case(w, REPORTER)
    statements = []

    def count(*_a, **_k):
        statements.append(1)

    def run():
        statements.clear()
        event.listen(main.engine, "before_cursor_execute", count)
        try:
            r = client.get("/api/admin/cases", params={"q": "Cliff"},
                           headers=_ha())
        finally:
            event.remove(main.engine, "before_cursor_execute", count)
        assert r.status_code == 200, r.text
        return len(statements), len(r.json()["cases"])

    run()               # the first admin request fills the session caches
    few, rows = run()
    _open_case(w, REPORTER2, file_tokens=[_token(w, REPORTER2)])
    _open_case(w, REPORTER3)
    many, more = run()
    assert more == rows + 2
    assert many == few


def test_the_case_view_shows_both_sides_without_a_travellers_address(admins):
    w = admins
    report = _open_case(w, description="It shows a person undressed.",
                        file_tokens=[_token(w, REPORTER), _token(w, REPORTER)])
    r = client.get(f"/api/admin/cases/{report.id}", headers=_ha(RO))
    assert r.status_code == 200, r.text
    v = r.json()
    assert v["case"]["case_ref"] == report.case_ref
    assert v["case"]["description"] == "It shows a person undressed."
    assert v["case"]["status"] == "New" and v["case"]["sensitive"] is True
    assert v["case"]["category_label"] == "Pornography or explicit content"
    assert v["photo"]["image_url"] == "/uploads/p.jpg"
    assert v["photo"]["state"] == "visible"
    assert len(v["evidence"]) == 2 and all(f["ref"] for f in v["evidence"])
    assert (v["reporter"]["id"], v["reporter"]["name"]) == (
        w["users"][REPORTER][0], "cases_reporter")
    assert v["reporter"]["reports_made"] == 1
    assert v["reporter"]["reports_upheld"] == 0
    assert v["owner"]["id"] == w["users"][OWNER][0]
    assert v["owner"]["photos"] == 1 and v["owner"]["actions"] == []
    assert v["owner"]["past_cases"] == 0
    conv = v["conversations"]["reporter"]
    assert conv["ref"] and conv["status"] == "Open"
    assert conv["messages"][0]["sender"] == "support"
    assert v["conversations"]["owner"] is None
    assert [e["event"] for e in v["events"]] == ["created"]
    assert v["notes"] == [] and v["actions"] == [] and v["duplicates"] == []
    for email in (OWNER, REPORTER):
        assert email not in r.text
    assert client.get("/api/admin/cases/999999",
                      headers=_ha()).status_code == 404


def test_status_priority_and_assignee_each_leave_an_event(admins):
    w = admins
    report = _open_case(w)
    ref = _conv_ref(report.id, "reporter")
    r = _patch(report.id, AGENT, status="Under Review", priority="Low",
               assignee_email=ADMIN.upper(), note="Looking at it")
    assert r.status_code == 200, r.text
    c = r.json()["case"]
    assert (c["status"], c["priority"], c["assignee_email"]) == (
        "Under Review", "Low", ADMIN)
    assert _events(report.id)[1:] == [
        ("status", "New", "Under Review", "Looking at it", AGENT),
        ("priority", "High", "Low", None, AGENT),
        ("assigned", None, ADMIN, None, AGENT)]
    last = _app_messages(w, REPORTER, ref)[-1]
    assert last["kind"] == "status" and "Under review" in last["text"]
    assert last["from"] == "support"
    assert w["pushes"] == []          # an ordinary step is not worth a push
    # "We need more information" is.
    assert _patch(report.id, status="Awaiting More Information").status_code == 200
    assert w["pushes"] == [([REPORTER], "support",
                            {"title": "GoYo Chat Support", "ref": ref})]
    # Solving resolves the conversation; reopening opens it again.
    assert _patch(report.id, status="Resolved").status_code == 200
    assert _case_by_id(report.id).solved_at
    assert _conv(report.id, "reporter").status == "Resolved"
    assert len(w["pushes"]) == 2
    assert _patch(report.id, status="Under Review").status_code == 200
    assert _case_by_id(report.id).solved_at is None
    assert _conv(report.id, "reporter").status == "Open"
    assert len(w["pushes"]) == 2
    # The traveller reads the same words for Under Review and Action
    # Required, so moving between them says nothing.
    lines = len(_app_messages(w, REPORTER, ref))
    assert _patch(report.id, status="Action Required").status_code == 200
    assert len(_app_messages(w, REPORTER, ref)) == lines
    # null clears the assignee.
    assert _patch(report.id, assignee_email=None).status_code == 200
    assert _events(report.id)[-1][:3] == ("assigned", ADMIN, None)


def test_a_bad_patch_writes_nothing(admins):
    w = admins
    report = _open_case(w)
    for body in ({"status": "Done"}, {"priority": "Huge"},
                 {"assignee_email": REPORTER},
                 {"assignee_email": "nobody@x.com"},
                 {"escalate": True, "status": "Resolved"},
                 {"note": "only a note"}, {}):
        assert _patch(report.id, **body).status_code == 400, body
    assert _patch(report.id, RO, status="Resolved").status_code == 403
    assert [e[0] for e in _events(report.id)] == ["created"]
    assert _patch(999999, status="Resolved").status_code == 404


def test_escalating_makes_a_case_urgent_and_counts_on_the_bell(admins):
    w = admins
    report = _open_case(w, reason="spam")
    before = client.get("/api/admin/cases/attention", headers=_ha(RO))
    assert before.status_code == 200, before.text
    r = _patch(report.id, AGENT, escalate=True, note="Threats in the photo")
    assert r.status_code == 200, r.text
    c = r.json()["case"]
    assert (c["status"], c["priority"]) == ("Action Required", "Urgent")
    assert _events(report.id)[-1] == ("escalated", "New", "Action Required",
                                      "Threats in the photo", AGENT)
    after = client.get("/api/admin/cases/attention", headers=_ha(RO)).json()
    was = before.json()
    assert after["new"] == was["new"] - 1
    assert after["urgent"] == was["urgent"] + 1
    # Escalating moves a case from one figure to the other, so the bell's own
    # total does not budge.
    assert after["total"] == was["total"]


def test_the_bell_counts_a_new_urgent_case_once(admins):
    """`new` and `urgent` overlap; `total` is what the dot may show.

    A reason whose default_priority is Urgent -- which an admin sets from the
    Moderation setup screen -- opens every report under it New AND Urgent. Both
    figures count it, because "New" is not a solved status, so a panel adding
    the pair showed one case as two items wanting attention.
    """
    w = admins
    # Put back in a finally: report_categories is seeded ONCE and shared by
    # every test in this file, and seed_case_defaults never updates a row that
    # is already there. Leaving spam on Urgent made every later test that opens
    # a spam case get an Urgent one -- which this file's own priority
    # assertions then failed on, but only on a database a previous run had
    # already touched.
    def _priority(value):
        r = client.patch("/api/admin/report-categories/spam",
                         json={"default_priority": value}, headers=_ha())
        assert r.status_code == 200, r.text
    _priority("Urgent")
    try:
        before = client.get("/api/admin/cases/attention", headers=_ha(RO)).json()
        _open_case(w, reason="spam")
        after = client.get("/api/admin/cases/attention", headers=_ha(RO)).json()
        # In both figures, exactly once in the total.
        assert after["new"] == before["new"] + 1
        assert after["urgent"] == before["urgent"] + 1
        assert after["total"] == before["total"] + 1
        assert after["total"] < after["new"] + after["urgent"]
    finally:
        _priority("Normal")


def test_internal_notes_stay_on_the_server(admins):
    w = admins
    report = _open_case(w)
    url = f"/api/admin/cases/{report.id}/notes"
    r = client.post(url, json={"text": "Owner has two earlier warnings"},
                    headers=_ha(AGENT))
    assert r.status_code == 200, r.text
    v = client.get(f"/api/admin/cases/{report.id}", headers=_ha()).json()
    assert [(n["text"], n["author_email"]) for n in v["notes"]] == [
        ("Owner has two earlier warnings", AGENT)]
    assert client.post(url, json={"text": "  "},
                       headers=_ha()).status_code == 400
    assert client.post(url, json={"text": "x"},
                       headers=_ha(RO)).status_code == 403
    ref = _conv_ref(report.id, "reporter")
    seen = (json.dumps(_app_messages(w, REPORTER, ref))
            + client.get("/api/app/support/conversations",
                         headers=_h(w, REPORTER)).text)
    assert "earlier warnings" not in seen


def test_hide_and_restore_a_reported_photo(admins):
    w = admins
    report = _open_case(w)
    assert _photo_action(report.id, "hide", AGENT).status_code == 403
    assert _photo_action(report.id, "bury", MOD).status_code == 400
    r = _photo_action(report.id, "hide", MOD, note="Checking with legal")
    assert r.status_code == 200, r.text
    assert _photo_status(w) == "hidden"
    assert _wall(w, REPORTER2) == []
    own = _wall(w, OWNER)
    assert own[0]["status"] == "pending" and own[0]["hidden"] is True
    assert _photo_action(report.id, "restore", MOD).status_code == 200
    assert _photo_status(w) == "approved"
    assert [p["id"] for p in _wall(w, REPORTER2)] == [w["photo"]]
    assert _events(report.id)[1:] == [
        ("photo_hide", None, "hidden", "Checking with legal", MOD),
        ("photo_restore", "hidden", "approved", None, MOD)]


def test_restore_only_undoes_a_hide(admins):
    """A photo the safety check held is approved with keep (which closes its
    reports), never with restore."""
    w = admins
    report = _open_case(w)
    db = _db()
    try:
        db.get(main.VisitPhoto, w["photo"]).moderation_status = "pending"
        db.commit()
    finally:
        db.close()
    assert _photo_action(report.id, "restore", MOD).status_code == 409
    assert _photo_status(w) == "pending"
    assert _photo_action(report.id, "restore", MOD).status_code == 409
    assert _photo_action(report.id, "keep", MOD).status_code == 200
    assert _photo_status(w) == "approved"


def test_keeping_a_photo_closes_its_reports_and_tells_the_owner(admins):
    w = admins
    report = _open_case(w, description="Ask the owner about it.")
    text = "Someone reported your photo. We checked it, and it stays."
    r = _photo_action(report.id, "keep", MOD, owner_message=text)
    assert r.status_code == 200, r.text
    assert _photo_status(w) == "approved"
    row = _case_by_id(report.id)
    assert row.outcome == "kept" and row.closed_at
    ref = _conv_ref(report.id, "owner")
    msgs = _app_messages(w, OWNER, ref)
    assert [(m["text"], m["sender_name"]) for m in msgs] == [
        (text, "GoYo Chat Support")]
    assert w["pushes"] == [([OWNER], "support",
                            {"title": "GoYo Chat Support", "ref": ref})]
    seen = client.get("/api/app/support/conversations",
                      headers=_h(w, OWNER)).text + json.dumps(msgs)
    for secret in (REPORTER, "cases_reporter", "Ask the owner"):
        assert secret not in seen


def test_removing_a_photo_needs_photo_remove_and_deletes_it(admins):
    w = admins
    report = _open_case(w)
    assert _photo_action(report.id, "remove", AGENT).status_code == 403
    r = _photo_action(report.id, "remove", MOD, note="Explicit")
    assert r.status_code == 200, r.text
    assert _photo_status(w) == "gone"
    row = _case_by_id(report.id)
    assert row.photo_id is None and row.outcome == "removed"
    assert _events(report.id)[-1] == ("photo_remove", None, "removed",
                                      "Explicit", MOD)
    assert _photo_action(report.id, "hide", MOD).status_code == 409
    v = client.get(f"/api/admin/cases/{report.id}", headers=_ha()).json()
    assert v["photo"] is None


def test_a_case_from_before_cases_keeps_its_owner_when_the_photo_goes(admins):
    w = admins
    report = _open_case(w)
    _backdate(main.PhotoReport, report.id, owner_id=None)
    text = "We removed your photo because it broke the rules."
    r = _photo_action(report.id, "remove", MOD, owner_message=text)
    assert r.status_code == 200, r.text
    row = _case_by_id(report.id)
    assert row.photo_id is None
    assert row.owner_id == w["users"][OWNER][0]
    ref = _conv_ref(report.id, "owner")
    assert ref is not None
    assert [m["text"] for m in _app_messages(w, OWNER, ref)] == [text]
    assert text not in json.dumps(_app_messages(w, OWNER, "general"))
    assert _case_message(report.id, party="owner",
                         text="Anything else?").status_code == 200


def test_a_hidden_photo_its_owner_replaces_waits_for_review(admins,
                                                             monkeypatch):
    w = admins
    report = _open_case(w)
    assert _photo_action(report.id, "hide", MOD).status_code == 200
    monkeypatch.setattr(main, "_store_upload", lambda *a, **k: (
        "/uploads/new.jpg", (None, "{}")))
    r = client.put(f"/api/app/places/{w['place']}/photos/{w['photo']}",
                   files={"file": ("n.jpg", _jpeg(), "image/jpeg")},
                   headers=_h(w, OWNER))
    assert r.status_code == 200, r.text
    assert r.json()["review"] is True
    assert _photo_status(w) == "pending"


def test_an_upload_restriction_from_a_case_reaches_the_owner(admins,
                                                             monkeypatch):
    w = admins
    report = _open_case(w)
    assert _account_action(report.id, AGENT, kind="warning",
                           message=REASON).status_code == 403
    assert _account_action(report.id, MOD, kind="suspended",
                           message=REASON).status_code == 403
    assert _account_action(report.id, MOD, kind="photos_restricted",
                           message="short").status_code == 422
    assert _account_action(report.id, MOD, kind="banned",
                           message=REASON).status_code == 422
    r = _account_action(report.id, MOD, kind="photos_restricted", days=7,
                        message=REASON, note="Second time")
    assert r.status_code == 200, r.text
    assert OWNER not in r.text
    db = _db()
    try:
        a = db.query(main.ModerationAction).filter(
            main.ModerationAction.case_id == report.id).one()
        assert (a.kind, a.subject_email, a.reason, a.internal_note) == (
            "photos_restricted", OWNER, REASON, "Second time")
        assert a.expires_at and a.actor == MOD
    finally:
        db.close()
    ref = _conv_ref(report.id, "owner")
    assert [m["text"] for m in _app_messages(w, OWNER, ref)] == [REASON]
    convs = client.get("/api/app/support/conversations",
                       headers=_h(w, OWNER)).json()["conversations"]
    action = next(c for c in convs if c["ref"] == ref)["case"]["action"]
    assert action["kind"] == "photos_restricted" and action["can_appeal"]
    assert _events(report.id)[-1][:3] == ("account_action", None,
                                          "photos_restricted")
    v = client.get(f"/api/admin/cases/{report.id}", headers=_ha()).json()
    assert [a["kind"] for a in v["actions"]] == ["photos_restricted"]
    assert [a["kind"] for a in v["owner"]["actions"]] == ["photos_restricted"]
    assert OWNER not in json.dumps(v)
    # No new spot photos while it is in force.
    monkeypatch.setattr(main, "_store_upload",
                        lambda *a, **k: pytest.fail("stored"))
    r = client.put(f"/api/app/places/{w['place']}/photos/{w['photo']}",
                   files={"file": ("n.jpg", _jpeg(), "image/jpeg")},
                   headers=_h(w, OWNER))
    assert r.status_code == 403
    assert r.json()["detail"] == main._PHOTOS_RESTRICTED_COPY
    r = client.post(f"/api/app/places/{w['place']}/photos",
                    data={"user_email": OWNER},
                    files={"file": ("n.jpg", _jpeg(), "image/jpeg")},
                    headers=_h(w, OWNER))
    assert r.status_code == 403
    assert r.json()["detail"] == main._PHOTOS_RESTRICTED_COPY
    # Evidence and replies still go through, so they can answer.
    _token(w, OWNER)


def test_a_duplicate_is_closed_and_linked_both_ways(admins):
    w = admins
    first = _open_case(w, REPORTER)
    second = _open_case(w, REPORTER2)
    url = f"/api/admin/cases/{second.id}/duplicate"
    assert client.post(url, json={"of": second.case_ref},
                       headers=_ha()).status_code == 400
    assert client.post(url, json={"of": "GY-ZZZZZZ"},
                       headers=_ha()).status_code == 404
    assert client.post(url, json={"of": first.case_ref},
                       headers=_ha(RO)).status_code == 403
    r = client.post(url, json={"of": first.case_ref.lower()},
                    headers=_ha(AGENT))
    assert r.status_code == 200, r.text
    row = _case_by_id(second.id)
    assert row.duplicate_of == first.id
    assert row.status == "Closed" and row.solved_at
    assert _events(second.id)[-1][:3] == ("duplicate", None, first.case_ref)
    assert _events(first.id)[-1][:3] == ("duplicate_added", None,
                                         second.case_ref)
    back = client.post(f"/api/admin/cases/{first.id}/duplicate",
                       json={"of": str(second.id)}, headers=_ha())
    assert back.status_code == 400
    v = client.get(f"/api/admin/cases/{first.id}", headers=_ha()).json()
    assert [d["case_ref"] for d in v["duplicates"]] == [second.case_ref]
    v = client.get(f"/api/admin/cases/{second.id}", headers=_ha()).json()
    assert v["case"]["duplicate_of"]["case_ref"] == first.case_ref


def test_the_first_message_to_the_owner_opens_their_conversation(admins):
    w = admins
    report = _open_case(w, description="Ask the owner where this was taken.")
    for body in ({"party": "owner", "text": "Hi", "identity": "nope"},
                 {"party": "someone", "text": "Hi"},
                 {"party": "owner", "text": "  "}):
        assert _case_message(report.id, **body).status_code == 400, body
    assert _case_message(report.id, RO, party="owner",
                         text="Hi").status_code == 403
    assert _conv_ref(report.id, "owner") is None
    up = client.post("/api/admin/support/files",
                     files={"file": ("a.jpg", _jpeg(), "image/jpeg")},
                     headers=_ha(AGENT))
    assert up.status_code == 200, up.text
    token = up.json()["file_token"]
    r = _case_message(report.id, AGENT, party="owner", identity="goyo_team",
                      text="Could you tell us where this was taken?",
                      file_tokens=[token])
    assert r.status_code == 200, r.text
    ref = _conv_ref(report.id, "owner")
    msgs = _app_messages(w, OWNER, ref)
    assert msgs[-1]["sender_name"] == "GoYo Team"
    assert msgs[-1]["files"][0]["ref"] == token
    assert client.get(f"/api/app/support/files/{token}",
                      headers=_h(w, OWNER)).status_code == 200
    assert client.get(f"/api/app/support/files/{token}",
                      headers=_h(w, REPORTER)).status_code == 404
    assert w["pushes"] == [([OWNER], "support",
                            {"title": "GoYo Team", "ref": ref})]
    seen = json.dumps(msgs) + client.get("/api/app/support/conversations",
                                         headers=_h(w, OWNER)).text
    for secret in ("Ask the owner", "cases_reporter", REPORTER):
        assert secret not in seen
    v = client.get(f"/api/admin/cases/{report.id}", headers=_ha()).json()
    m = v["conversations"]["owner"]["messages"][-1]
    assert (m["identity"], m["author_email"]) == ("goyo_team", AGENT)
    assert m["files"][0]["ref"] == token
    assert _events(report.id)[-1][:3] == ("message", None, "owner")


def test_a_disabled_sender_name_cannot_be_used(admins):
    w = admins
    report = _open_case(w)
    db = _db()
    try:
        db.get(main.SupportIdentity, "goyo_team").enabled = False
        db.commit()
        assert _case_message(report.id, party="reporter", text="Hi",
                             identity="goyo_team").status_code == 400
    finally:
        db.get(main.SupportIdentity, "goyo_team").enabled = True
        db.commit()
        db.close()


def test_answering_the_reporter_marks_their_messages_read(admins):
    w = admins
    report = _open_case(w)
    ref = _conv_ref(report.id, "reporter")
    r = client.post(f"/api/app/support/conversations/{ref}/messages",
                    json={"text": "One more detail"}, headers=_h(w, REPORTER))
    assert r.status_code == 200, r.text
    assert _cases(q=report.case_ref)["cases"][0]["unread"] == 1
    assert _case_message(report.id, party="reporter",
                         text="Thank you").status_code == 200
    assert _cases(q=report.case_ref)["cases"][0]["unread"] == 0


# ── the Support inbox: case conversations beside the general threads ────────

def _inbox(**params):
    params.setdefault("page_size", 100)
    params.setdefault("kind", "all")
    r = client.get("/api/admin/support", params=params, headers=_ha())
    assert r.status_code == 200, r.text
    return r.json()


def _say(w, email, ref, text):
    r = client.post(f"/api/app/support/conversations/{ref}/messages",
                    json={"text": text}, headers=_h(w, email))
    assert r.status_code == 200, r.text


def test_the_inbox_lists_case_conversations_beside_the_general_thread(admins):
    w = admins
    report = _open_case(w)
    case_ref = _conv_ref(report.id, "reporter")
    _say(w, REPORTER, "general", "A general question")
    _say(w, REPORTER, case_ref, "About my report")
    rows = [t for t in _inbox(q=REPORTER)["threads"]
            if t["email"] == REPORTER]
    by_kind = {t["kind"]: t for t in rows}
    assert set(by_kind) == {"general", "case"} and len(rows) == 2
    general, case = by_kind["general"], by_kind["case"]
    assert general["conversation_id"] is None and general["case_ref"] is None
    assert (general["preview"], general["unread"]) == ("A general question", 1)
    assert case["conversation_id"] == _conv(report.id, "reporter").id
    assert (case["case_ref"], case["case_id"], case["party"]) == (
        report.case_ref, report.id, "reporter")
    assert case["category_label"] == "Pornography or explicit content"
    assert (case["preview"], case["unread"]) == ("About my report", 1)
    assert case["status"] == "Open"
    assert {t["kind"] for t in _inbox(q=REPORTER, kind="case")["threads"]
            if t["email"] == REPORTER} == {"case"}
    assert [t["conversation_id"] for t in _inbox(
        case_ref=report.case_ref.lower())["threads"]] == [case["conversation_id"]]
    assert client.get("/api/admin/support", params={"kind": "other"},
                      headers=_ha()).status_code == 400
    # waiting and counts are per conversation.
    db = _db()
    try:
        pairs = (db.query(main.SupportMessage.user_email,
                          main.SupportMessage.conversation_id)
                 .filter(main.SupportMessage.sender == "user",
                         main.SupportMessage.read == False)  # noqa: E712
                 .distinct().count())
    finally:
        db.close()
    whole = _inbox()
    assert whole["waiting"] == pairs
    assert sum(whole["counts"].values()) == whole["total"]


def test_by_default_the_inbox_lists_general_threads_as_before(admins):
    """The panel live today keys rows by address and opens them through
    /api/admin/support/{email}: until the new panel asks for kind=all, it
    must see only general threads."""
    w = admins
    report = _open_case(w)
    _say(w, REPORTER, _conv_ref(report.id, "reporter"), "About my report")
    r = client.get("/api/admin/support", params={"page_size": 100},
                   headers=_ha())
    assert r.status_code == 200, r.text
    body = r.json()
    assert all(t["conversation_id"] is None for t in body["threads"])
    assert REPORTER not in {t["email"] for t in body["threads"]}
    assert sum(body["counts"].values()) == body["total"]
    every = _inbox()
    assert REPORTER in {t["email"] for t in every["threads"]}
    assert every["waiting"] > body["waiting"]


def test_the_general_thread_no_longer_carries_case_messages(admins):
    w = admins
    report = _open_case(w)
    _say(w, REPORTER, "general", "A general question")
    _say(w, REPORTER, _conv_ref(report.id, "reporter"), "About my report")
    r = client.get(f"/api/admin/support/{REPORTER}", headers=_ha())
    assert r.status_code == 200, r.text
    assert [m["text"] for m in r.json()["messages"]] == ["A general question"]


def test_a_general_reply_reaches_the_traveller_by_push_and_bell(admins):
    w = admins
    report = _open_case(w)
    _say(w, REPORTER, "general", "A general question")
    _say(w, REPORTER, _conv_ref(report.id, "reporter"), "About my report")
    r = client.post("/api/admin/support/reply",
                    json={"email": REPORTER, "text": "Happy to help",
                          "identity": "goyo_team"}, headers=_ha(AGENT))
    assert r.status_code == 200, r.text
    assert w["pushes"] == [([REPORTER], "support",
                            {"title": "GoYo Team", "ref": "general"})]
    db = _db()
    try:
        bells = [json.loads(n.payload) for n in db.query(
            main.ConnectNotification).filter(
            main.ConnectNotification.user_email == REPORTER)]
    finally:
        db.close()
    assert [(b["kind"], b["ref"]) for b in bells] == [
        ("support_message", "general")]
    msgs = _app_messages(w, REPORTER, "general")
    assert (msgs[-1]["text"], msgs[-1]["sender_name"]) == (
        "Happy to help", "GoYo Team")
    # Answering the general thread leaves the case's question waiting.
    rows = {t["kind"]: t for t in _inbox(q=REPORTER)["threads"]}
    assert (rows["general"]["unread"], rows["case"]["unread"]) == (0, 1)
    assert client.post("/api/admin/support/reply",
                       json={"email": REPORTER, "text": "x",
                             "identity": "nope"},
                       headers=_ha()).status_code == 400


@pytest.mark.parametrize("reason,warned", [("explicit", True),
                                           ("hate_violence", True),
                                           ("spam", False)])
def test_the_inbox_is_told_when_a_case_is_reported_as_explicit(admins, reason,
                                                               warned):
    """So an evidence tile can warn before it is on screen.

    The Moderation Centre has always been sent this; the inbox was not, and
    its tiles therefore offered a traveller's file with no word of what it
    had been reported for. It cannot be worked out on the panel's side
    either: the only field the inbox had was `category_label`, which an
    admin can rename on Moderation setup, while the server's own test is the
    raw reason key.
    """
    w = admins
    report = _open_case(w, REPORTER3, reason=reason)
    conv = _conv(report.id, "reporter")
    r = client.get(f"/api/admin/support/conversations/{conv.id}", headers=_ha())
    assert r.status_code == 200, r.text
    assert r.json()["case"]["sensitive"] is warned


def test_a_case_conversation_is_worked_from_the_inbox(admins):
    w = admins
    report = _open_case(w)
    conv = _conv(report.id, "reporter")
    _say(w, REPORTER, conv.ref, "About my report")
    url = f"/api/admin/support/conversations/{conv.id}"
    r = client.get(url, headers=_ha(RO))
    assert r.status_code == 200, r.text
    d = r.json()
    assert d["conversation"]["party"] == "reporter"
    assert d["conversation"]["user_id"] == w["users"][REPORTER][0]
    assert d["conversation"]["user_name"] == "cases_reporter"
    assert d["case"]["case_ref"] == report.case_ref and d["case"]["id"] == report.id
    assert [m["text"] for m in d["messages"]][-1] == "About my report"
    assert d["notes"] == []
    assert client.get("/api/admin/support/conversations/999999",
                      headers=_ha()).status_code == 404
    assert client.patch(url, json={"status": "Resolved"},
                        headers=_ha(RO)).status_code == 403
    assert client.patch(url, json={"status": "Closed"},
                        headers=_ha()).status_code == 400
    r = client.patch(url, json={"status": "Resolved", "assignee_email": AGENT},
                     headers=_ha(AGENT))
    assert r.status_code == 200, r.text
    c = _conv(report.id, "reporter")
    assert (c.status, c.assignee_email) == ("Resolved", AGENT) and c.resolved_at
    r = client.post(f"{url}/messages", json={"text": "Thanks, we're on it"},
                    headers=_ha(AGENT))
    assert r.status_code == 200, r.text
    assert w["pushes"] == [([REPORTER], "support",
                            {"title": "GoYo Chat Support", "ref": conv.ref})]
    assert _events(report.id)[-1][:3] == ("message", None, "reporter")
    assert [t["unread"] for t in _inbox(q=REPORTER)["threads"]
            if t["kind"] == "case"] == [0]
    r = client.post(f"{url}/notes", json={"text": "Reporter seems sincere"},
                    headers=_ha(AGENT))
    assert r.status_code == 200, r.text
    d = client.get(url, headers=_ha()).json()
    assert [n["text"] for n in d["notes"]] == ["Reporter seems sincere"]
    v = client.get(f"/api/admin/cases/{report.id}", headers=_ha()).json()
    assert [n["text"] for n in v["notes"]] == ["Reporter seems sincere"]
    seen = json.dumps(_app_messages(w, REPORTER, conv.ref))
    assert "sincere" not in seen


def test_general_thread_notes_are_kept_by_account(admins):
    w = admins
    _say(w, REPORTER, "general", "A general question")
    url = f"/api/admin/support/notes/{REPORTER}"
    assert client.post(url, json={"text": " "},
                       headers=_ha()).status_code == 400
    assert client.post(url, json={"text": "x"},
                       headers=_ha(RO)).status_code == 403
    assert client.post("/api/admin/support/notes/nobody@x.com",
                       json={"text": "x"}, headers=_ha()).status_code == 404
    r = client.post(url, json={"text": "Asked twice about refunds"},
                    headers=_ha(AGENT))
    assert r.status_code == 200, r.text
    d = client.get(f"/api/admin/support/{REPORTER}", headers=_ha()).json()
    assert [(n["text"], n["author_email"]) for n in d["notes"]] == [
        ("Asked twice about refunds", AGENT)]
    db = _db()
    try:
        note = db.query(main.InternalNote).filter(
            main.InternalNote.text == "Asked twice about refunds").one()
        assert note.user_id == w["users"][REPORTER][0]
        assert note.case_id is None and note.conversation_id is None
        db.delete(note)
        db.commit()
    finally:
        db.close()
    assert "refunds" not in json.dumps(_app_messages(w, REPORTER, "general"))


# ── settings: report categories and sender names ────────────────────────────

def test_categories_are_added_relabelled_and_switched_off_never_deleted(admins):
    w = admins
    url = "/api/admin/report-categories"
    made = []
    try:
        r = client.get(url, headers=_ha(RO))
        assert r.status_code == 200, r.text
        cats = {c["key"]: c for c in r.json()["categories"]}
        assert {k for k, c in cats.items() if c["seeded"]} == set(
            main.PHOTO_REPORT_REASONS)
        assert cats["explicit"]["hides_photo"] is True
        body = {"label": "Privacy issue", "hides_photo": True,
                "default_priority": "High"}
        assert client.post(url, json=body, headers=_ha(MOD)).status_code == 403
        assert client.post(url, json={"label": " "},
                           headers=_ha()).status_code == 400
        assert client.post(url, json={**body, "default_priority": "Huge"},
                           headers=_ha()).status_code == 400
        r = client.post(url, json=body, headers=_ha())
        assert r.status_code == 200, r.text
        made.append(r.json()["category"]["key"])
        assert made[0] == "privacy_issue"
        r = client.post(url, json=body, headers=_ha())
        made.append(r.json()["category"]["key"])
        assert made[1] == "privacy_issue_2"
        app = client.get("/api/app/report-categories").json()["categories"]
        assert "Privacy issue" in [c["label"] for c in app]
        r = client.patch(f"{url}/privacy_issue",
                         json={"label": "Privacy", "enabled": False},
                         headers=_ha())
        assert r.status_code == 200, r.text
        assert r.json()["category"]["label"] == "Privacy"
        app = client.get("/api/app/report-categories").json()["categories"]
        assert "privacy_issue" not in [c["key"] for c in app]
        assert _report(w, reason="privacy_issue").status_code == 400
        assert client.patch(f"{url}/explicit", json={"label": "Explicit"},
                            headers=_ha()).status_code == 200
        assert client.patch(f"{url}/nope", json={"label": "Nope"},
                            headers=_ha()).status_code == 404
        assert client.delete(f"{url}/privacy_issue",
                             headers=_ha()).status_code == 405
    finally:
        db = _db()
        try:
            db.query(main.ReportCategory).filter(
                main.ReportCategory.key.in_(made or ["-"])).delete(
                synchronize_session=False)
            db.get(main.ReportCategory, "explicit").label = (
                main.PHOTO_REPORT_REASONS["explicit"])
            db.commit()
        finally:
            db.close()


def test_the_last_enabled_category_cannot_be_switched_off(admins):
    db = _db()
    others = [c.key for c in db.query(main.ReportCategory).filter(
        main.ReportCategory.enabled == True,           # noqa: E712
        main.ReportCategory.key != "spam")]
    try:
        for key in others:
            db.get(main.ReportCategory, key).enabled = False
        db.commit()
        r = client.patch("/api/admin/report-categories/spam",
                         json={"enabled": False}, headers=_ha())
        assert r.status_code == 400
    finally:
        for key in others:
            db.get(main.ReportCategory, key).enabled = True
        db.commit()
        db.close()


def test_sender_names_are_added_and_the_default_stays_on(admins):
    w = admins
    url = "/api/admin/support-identities"
    try:
        r = client.get(url, headers=_ha(AGENT))
        assert r.status_code == 200, r.text
        names = {i["key"]: i for i in r.json()["identities"]}
        assert names["goyo_support"]["is_default"] is True
        assert names["goyo_team"]["display_name"] == "GoYo Team"
        assert client.post(url, json={"display_name": "GoYo Safety"},
                           headers=_ha(MOD)).status_code == 403
        r = client.post(url, json={"display_name": "GoYo Safety"},
                        headers=_ha())
        assert r.status_code == 200, r.text
        assert r.json()["identity"]["key"] == "goyo_safety"
        assert client.post(url, json={"display_name": "goyo safety"},
                           headers=_ha()).status_code == 409
        assert client.patch(f"{url}/goyo_support", json={"enabled": False},
                            headers=_ha()).status_code == 400
        r = client.patch(f"{url}/goyo_safety", json={"is_default": True},
                         headers=_ha())
        assert r.status_code == 200, r.text
        names = {i["key"]: i for i in client.get(url, headers=_ha())
                 .json()["identities"]}
        assert [k for k, i in names.items() if i["is_default"]] == [
            "goyo_safety"]
        report = _open_case(w)
        assert _case_message(report.id, party="reporter",
                             text="Hello").status_code == 200
        msgs = _app_messages(w, REPORTER, _conv_ref(report.id, "reporter"))
        assert msgs[-1]["sender_name"] == "GoYo Safety"
        assert client.patch(f"{url}/goyo_support", json={"is_default": True},
                            headers=_ha()).status_code == 200
        assert client.patch(f"{url}/goyo_safety", json={"enabled": False},
                            headers=_ha()).status_code == 200
        assert client.delete(f"{url}/goyo_safety",
                             headers=_ha()).status_code == 405
    finally:
        db = _db()
        try:
            db.query(main.SupportIdentity).filter(
                main.SupportIdentity.key == "goyo_safety").delete(
                synchronize_session=False)
            for row in db.query(main.SupportIdentity):
                row.is_default = row.key == "goyo_support"
                row.enabled = True
            db.commit()
        finally:
            db.close()


# ── lifecycle: evidence goes a week after the case is solved ────────────────

def _files(**where):
    db = _db()
    try:
        q = db.query(main.CaseFile)
        for col, value in where.items():
            q = q.filter(getattr(main.CaseFile, col) == value)
        return [(f.ref, f.storage_key, f.deleted_at) for f in q.order_by(
            main.CaseFile.id)]
    finally:
        db.close()


def _jobs(reason):
    db = _db()
    try:
        return [k for j in db.query(main.MediaDeletionJob).filter(
            main.MediaDeletionJob.reason == reason)
            for k in json.loads(j.all_keys or "[]")]
    finally:
        db.close()


@pytest.fixture
def no_jobs(monkeypatch):
    """Media deletion jobs these tests queue, cleared after. The maintenance
    thread main starts at import is parked meanwhile: it looks both sweeps
    up on every loop, and running mid-test it would take these files and
    these jobs first."""
    monkeypatch.setattr(main, "run_scheduled_maintenance",
                        lambda force=False: {})
    monkeypatch.setattr(main, "run_media_deletion_sweep", lambda: {})
    reasons = ("case_files_expired", "case_files_unclaimed",
               "photo_report_expired", "account_purge")
    yield
    db = _db()
    try:
        db.query(main.MediaDeletionJob).filter(
            main.MediaDeletionJob.reason.in_(reasons)).delete(
            synchronize_session=False)
        db.commit()
    finally:
        db.close()


def _sweep(fn):
    db = _db()
    try:
        return fn(db)
    finally:
        db.close()


def _backdate(model, row_id, **cols):
    db = _db()
    try:
        row = db.get(model, row_id)
        for col, value in cols.items():
            setattr(row, col, value)
        db.commit()
    finally:
        db.close()


def _days_ago(days, utc=False):
    from datetime import datetime, timedelta
    now = datetime.utcnow() if utc else datetime.now()
    return (now - timedelta(days=days)).isoformat()


def _age_files(**where):
    """Make these files a week and a day old: a file sent after its case was
    solved still gets its week."""
    db = _db()
    try:
        q = db.query(main.CaseFile)
        for col, value in where.items():
            q = q.filter(getattr(main.CaseFile, col) == value)
        q.update({main.CaseFile.claimed_at: _days_ago(8)},
                 synchronize_session=False)
        db.commit()
    finally:
        db.close()


def test_solving_a_case_closes_its_report_and_reopening_opens_it(admins):
    w = admins
    report = _open_case(w)
    assert _patch(report.id, status="Rejected").status_code == 200
    row = _case_by_id(report.id)
    assert row.closed_at and row.outcome is None and row.solved_at
    assert _patch(report.id, status="Under Review").status_code == 200
    row = _case_by_id(report.id)
    assert row.closed_at is None and row.solved_at is None


def test_evidence_is_deleted_a_week_after_its_case_is_solved(admins, no_jobs):
    w = admins
    report = _open_case(w, file_tokens=[_token(w, REPORTER),
                                        _token(w, REPORTER)])
    ref = _conv_ref(report.id, "reporter")
    r = client.post(f"/api/app/support/conversations/{ref}/messages",
                    json={"file_tokens": [_token(w, REPORTER)]},
                    headers=_h(w, REPORTER))
    assert r.status_code == 200, r.text
    assert _patch(report.id, status="Resolved").status_code == 200
    assert _sweep(main.expire_case_files) == 0       # not a week yet
    _backdate(main.PhotoReport, report.id, solved_at=_days_ago(8, utc=True))
    assert _sweep(main.expire_case_files) == 0       # the files are new
    _age_files(case_id=report.id)
    assert _sweep(main.expire_case_files) == 3
    files = _files(case_id=report.id)
    assert len(files) == 3 and all(f[2] for f in files)
    assert set(_jobs("case_files_expired")) >= {f[1] for f in files}
    assert _events(report.id)[-1][:1] == ("evidence_deleted",)
    v = client.get(f"/api/admin/cases/{report.id}", headers=_ha()).json()
    assert all(f["deleted"] for f in v["evidence"])
    r = client.get(f"/api/admin/support/files/{files[0][0]}", headers=_ha())
    assert r.status_code == 410
    assert _sweep(main.expire_case_files) == 0       # once only


def test_a_reopened_case_keeps_its_evidence(admins, no_jobs):
    w = admins
    report = _open_case(w, file_tokens=[_token(w, REPORTER)])
    assert _patch(report.id, status="Resolved").status_code == 200
    assert _patch(report.id, status="Under Review").status_code == 200
    _age_files(case_id=report.id)
    assert _sweep(main.expire_case_files) == 0
    assert not _files(case_id=report.id)[0][2]


def test_general_thread_images_go_a_week_after_it_is_resolved(admins,
                                                              no_jobs):
    w = admins
    r = client.post("/api/app/support/conversations/general/messages",
                    json={"text": "See this", "file_tokens": [
                        _token(w, REPORTER)]}, headers=_h(w, REPORTER))
    assert r.status_code == 200, r.text
    uid = w["users"][REPORTER][0]
    assert client.patch(f"/api/admin/support/{REPORTER}",
                        json={"status": "Resolved"},
                        headers=_ha()).status_code == 200
    assert _sweep(main.expire_case_files) == 0
    db = _db()
    try:
        db.query(main.SupportThread).filter(
            main.SupportThread.user_email == REPORTER).update(
            {main.SupportThread.resolved_at: _days_ago(8)})
        db.commit()
    finally:
        db.close()
    _age_files(user_id=uid)
    assert _sweep(main.expire_case_files) == 1
    assert all(f[2] for f in _files(user_id=uid))


def test_writing_again_reopens_a_resolved_general_thread(admins, no_jobs):
    """Its images are kept until the new question is settled too."""
    w = admins
    assert client.post("/api/app/support/conversations/general/messages",
                       json={"text": "First question"},
                       headers=_h(w, REPORTER)).status_code == 200
    assert client.patch(f"/api/admin/support/{REPORTER}",
                        json={"status": "Resolved"},
                        headers=_ha()).status_code == 200
    db = _db()
    try:
        db.query(main.SupportThread).filter(
            main.SupportThread.user_email == REPORTER).update(
            {main.SupportThread.resolved_at: _days_ago(30)})
        db.commit()
    finally:
        db.close()
    r = client.post("/api/app/support/conversations/general/messages",
                    json={"text": "A new problem", "file_tokens": [
                        _token(w, REPORTER)]}, headers=_h(w, REPORTER))
    assert r.status_code == 200, r.text
    thread = client.get(f"/api/admin/support/{REPORTER}",
                        headers=_ha()).json()["thread"]
    assert (thread["status"], thread["resolved_at"]) == ("Open", None)
    uid = w["users"][REPORTER][0]
    _age_files(user_id=uid)
    assert _sweep(main.expire_case_files) == 0
    assert not any(f[2] for f in _files(user_id=uid))


def test_an_upload_nothing_claims_goes_after_a_day(admins, no_jobs):
    w = admins
    old, fresh = _token(w, REPORTER), _token(w, REPORTER)
    db = _db()
    try:
        row = db.query(main.CaseFile).filter(main.CaseFile.ref == old).one()
        key = row.storage_key
        row.created_at = _days_ago(2)
        db.commit()
    finally:
        db.close()
    assert _sweep(main.sweep_unclaimed_case_files) == 1
    assert _files(ref=old) == [] and len(_files(ref=fresh)) == 1
    assert key in _jobs("case_files_unclaimed")


def test_the_orphan_sweep_deletes_only_old_unreferenced_evidence(admins,
                                                                monkeypatch):
    from datetime import datetime, timedelta, timezone
    w = admins
    db = _db()
    try:
        db.add(main.CaseFile(ref="cases-live-file", uploader="traveller",
                             storage_key="evidence/cases_live.bin",
                             uploader_id=w["users"][REPORTER][0],
                             user_id=w["users"][REPORTER][0],
                             content_type="image/jpeg", bytes=1,
                             created_at=_days_ago(3)))
        db.commit()
    finally:
        db.close()
    old = datetime.now(timezone.utc) - timedelta(days=3)
    young = datetime.now(timezone.utc) - timedelta(minutes=5)

    class Bucket:
        deleted = []

        def get_paginator(self, _name):
            class Pages:
                def paginate(self, Bucket, Prefix):
                    assert Prefix == "evidence/"
                    yield {"Contents": [
                        {"Key": "evidence/cases_live.bin", "LastModified": old},
                        {"Key": "evidence/cases_orphan.bin",
                         "LastModified": old},
                        {"Key": "evidence/cases_young.bin",
                         "LastModified": young}]}
            return Pages()

        def delete_object(self, Bucket, Key):
            self.deleted.append(Key)

    bucket = Bucket()
    monkeypatch.setattr(main, "_USE_R2", True)
    monkeypatch.setattr(main, "_r2_client", lambda: bucket)
    assert _sweep(main.sweep_orphaned_case_objects) == 1
    assert bucket.deleted == ["evidence/cases_orphan.bin"]


# ── lifecycle: account purge and retention ──────────────────────────────────

def _purge(w, email):
    db = _db()
    try:
        return main.purge_personal_data(db, email,
                                        user_id=w["users"][email][0])
    finally:
        db.close()


def _count(model, *where):
    db = _db()
    try:
        return db.query(model).filter(*where).count()
    finally:
        db.close()


def test_purging_the_reporter_takes_their_cases_with_everything_in_them(
        admins, no_jobs):
    w = admins
    report = _open_case(w, description="Personal words",
                        file_tokens=[_token(w, REPORTER)])
    assert _case_message(report.id, party="owner",
                         text="About your photo").status_code == 200
    client.post(f"/api/admin/cases/{report.id}/notes", json={"text": "n"},
                headers=_ha())
    keys = [f[1] for f in _files(case_id=report.id)]
    convs = [_conv(report.id, p).id for p in ("reporter", "owner")]
    assert _count(main.ConnectNotification,
                  main.ConnectNotification.user_email == OWNER,
                  main.ConnectNotification.payload.contains(
                      '"kind": "support_message"')) == 1
    _purge(w, REPORTER)
    assert _case_by_id(report.id) is None
    for model, col in ((main.SupportConversation,
                        main.SupportConversation.case_id),
                       (main.CaseEvent, main.CaseEvent.case_id),
                       (main.InternalNote, main.InternalNote.case_id),
                       (main.CaseFile, main.CaseFile.case_id)):
        assert _count(model, col == report.id) == 0, model
    assert _count(main.SupportMessage,
                  main.SupportMessage.conversation_id.in_(convs)) == 0
    assert set(_jobs("account_purge")) >= set(keys)
    # The owner's bell no longer points at a conversation that is gone.
    assert _count(main.ConnectNotification,
                  main.ConnectNotification.user_email == OWNER,
                  main.ConnectNotification.payload.contains(
                      '"kind": "support_message"')) == 0


def test_purging_the_owner_keeps_the_case_and_forgets_whose_photo_it_was(
        admins, no_jobs):
    w = admins
    report = _open_case(w)
    up = client.post("/api/admin/support/files",
                     files={"file": ("a.jpg", _jpeg(), "image/jpeg")},
                     headers=_ha())
    token = up.json()["file_token"]
    assert _case_message(report.id, party="owner", text="Hello",
                         file_tokens=[token]).status_code == 200
    owner_conv = _conv(report.id, "owner").id
    _purge(w, OWNER)
    row = _case_by_id(report.id)
    assert row is not None and row.owner_id is None and row.photo_id is None
    assert _conv(report.id, "owner") is None
    assert _conv(report.id, "reporter") is not None
    assert _count(main.SupportMessage,
                  main.SupportMessage.conversation_id == owner_conv) == 0
    assert _files(ref=token) == []
    v = client.get(f"/api/admin/cases/{report.id}", headers=_ha()).json()
    assert v["owner"] is None and v["conversations"]["owner"] is None


def test_retention_takes_a_closed_cases_children_with_it(admins, no_jobs):
    import retention
    w = admins
    report = _open_case(w, file_tokens=[_token(w, REPORTER)])
    keys = [f[1] for f in _files(case_id=report.id)]
    assert _patch(report.id, status="Resolved").status_code == 200
    _backdate(main.PhotoReport, report.id, closed_at=_days_ago(800, utc=True))
    policy = next(p for p in retention.POLICIES if p.name == "photo_reports")
    db = _db()
    try:
        retention._expire(db, main.PhotoReport, policy)
    finally:
        db.close()
    assert _case_by_id(report.id) is None
    assert _count(main.SupportConversation,
                  main.SupportConversation.case_id == report.id) == 0
    assert _count(main.CaseEvent, main.CaseEvent.case_id == report.id) == 0
    assert _files(case_id=report.id) == []
    assert set(_jobs("photo_report_expired")) >= set(keys)


# ── reserved names ──────────────────────────────────────────────────────────

@pytest.mark.parametrize("name", ["GoYo Support", "goyo_chat_support",
                                  "GoYoTeam", "Go Yo Official", "goyosupport1"])
def test_a_name_that_reads_like_goyos_own_is_refused(name):
    assert main.reserved_name(name)


@pytest.mark.parametrize("name", ["Anna", "goyo_fan", "Team Goa"])
def test_ordinary_names_pass(name):
    assert not main.reserved_name(name)


def test_the_photos_restricted_copy_names_no_missing_screen():
    assert "Account" not in main._PHOTOS_RESTRICTED_COPY
    assert "GoYo Chat Support" in main._PHOTOS_RESTRICTED_COPY


def test_usernames_and_profile_names_refuse_goyos_own(admins):
    w = admins
    with pytest.raises(main.HTTPException):
        main.validate_username("GoYo_Support")
    assert main.validate_username("anna_k") == "anna_k"
    url = f"/api/app/user/{REPORTER}"
    r = client.put(url, json={"first_name": "GoYo", "last_name": "Team"},
                   headers=_h(w, REPORTER))
    assert r.status_code == 400
    assert r.json()["detail"] == main.RESERVED_NAME_COPY
    assert client.put(url, json={"first_name": "Anna"},
                      headers=_h(w, REPORTER)).status_code == 200
    # A name someone already has is left alone.
    db = _db()
    try:
        u = db.get(main.User, w["users"][REPORTER][0])
        u.first_name, u.last_name = "GoYo", "Team"
        db.commit()
    finally:
        db.close()
    assert client.put(url, json={"last_name": "Team", "address": "Leith"},
                      headers=_h(w, REPORTER)).status_code == 200


def _signup(first, last):
    ticket = main.create_signup_ticket("cases_new_person@x.com", "google")
    return client.post("/api/auth/signup/complete", json={
        "signup_ticket": ticket, "code": "000000", "first_name": first,
        "last_name": last, "dob": "1990-01-01", "gender": "female"})


def test_sign_up_refuses_goyos_own_names_before_the_code_check():
    r = _signup("GoYo", "Support")
    assert r.status_code == 400
    assert r.json()["detail"] == main.RESERVED_NAME_COPY
    assert _signup("Sam", "Rivers").status_code == 401     # on to the code
