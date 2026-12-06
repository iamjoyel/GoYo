"""GoYo Chat Support: the traveller's side (design: .claude/workflow/
case-support/design.md).

A traveller has their general thread ("general", every message from before
cases) and one conversation per case they are part of: as the reporter, or
as the photo's owner once an admin writes to them. The two parties of a case
never share a conversation, and the app never sees an id, the other party,
an admin's address, an internal note, or the reporter's words or files.
"""
import io
import json
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_support_conversations.db")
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
from sqlalchemy import select  # noqa: E402

client = TestClient(main.app)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


REPORTER = "sconv_reporter@x.com"
OWNER = "sconv_owner@x.com"
OTHER = "sconv_other@x.com"
ADMIN = "sconv_admin@x.com"
DESCRIPTION = "Distinctive words only the reporter wrote down"
_coords = iter(range(1, 10_000))


def _db():
    return main.SessionLocal()


def _clean(db):
    ids = [u.id for u in db.query(main.User).filter(
        main.User.email.like("sconv_%"))]
    rids = [r.id for r in db.query(main.PhotoReport).filter(
        main.PhotoReport.reporter_id.in_(ids or [-1]))]
    live = select(main.PhotoReport.id)
    for model in (main.CaseEvent, main.SupportConversation,
                  main.InternalNote):
        db.query(model).filter(model.case_id.in_(rids or [-1])).delete(
            synchronize_session=False)
        db.query(model).filter(model.case_id.isnot(None),
                               ~model.case_id.in_(live)).delete(
            synchronize_session=False)
    db.query(main.CaseFile).filter(main.CaseFile.uploader_id.in_(
        ids or [-1])).delete(synchronize_session=False)
    db.query(main.ModerationAppeal).filter(
        main.ModerationAppeal.user_email.like("sconv_%")).delete(
        synchronize_session=False)
    db.query(main.ModerationAction).filter(
        main.ModerationAction.subject_email.like("sconv_%")).delete(
        synchronize_session=False)
    db.query(main.ConnectNotification).filter(
        main.ConnectNotification.user_email.like("sconv_%")).delete(
        synchronize_session=False)
    db.query(main.SupportMessage).filter(
        main.SupportMessage.user_email.like("sconv_%")).delete(
        synchronize_session=False)
    db.query(main.PhotoReport).filter(main.PhotoReport.id.in_(
        rids or [-1])).delete(synchronize_session=False)
    db.query(main.VisitPhoto).filter(main.VisitPhoto.user_id.in_(
        ids or [-1])).delete(synchronize_session=False)
    db.query(main.Place).filter(main.Place.place_name == "Harbour Steps").delete(
        synchronize_session=False)
    db.query(main.User).filter(main.User.id.in_(ids or [-1])).delete(
        synchronize_session=False)
    db.commit()


@pytest.fixture
def world(monkeypatch, tmp_path):
    """A case: REPORTER reported OWNER's photo with words and an image, and
    an admin has written to OWNER about it."""
    monkeypatch.setattr(main, "PRIVATE_UPLOAD_DIR", str(tmp_path / "private"))
    pushes, live = [], []
    monkeypatch.setattr(main, "_push_to_devices",
                        lambda db, who, kind, payload: pushes.append(
                            (list(who), kind, payload)))
    monkeypatch.setattr(main._connect_ws, "push",
                        lambda email, payload: live.append((email, payload)))
    db = _db()
    _clean(db)
    users = {}
    for email, role in ((REPORTER, "User"), (OWNER, "User"),
                        (OTHER, "User"), (ADMIN, "Admin")):
        u = main.User(user_name=email.split("@")[0], email=email,
                      password="x", role=role, status="Active",
                      joined="2026-01-01")
        db.add(u)
        db.flush()
        users[email] = (u.id, u.email_since)
    n = next(_coords)
    place = main.Place(place_name="Harbour Steps", latitude=-10.0 - n * 0.01,
                       longitude=-20.0 - n * 0.01, description="x", rating=0,
                       num_ratings=0, status="approved",
                       created_at="2026-01-01")
    db.add(place)
    db.flush()
    photo = main.VisitPhoto(user_id=users[OWNER][0], user_email=OWNER,
                            place_id=place.id, image_url="/uploads/own.jpg",
                            created_at="2026-12-01")
    db.add(photo)
    db.commit()
    w = {"place": place.id, "photo": photo.id, "users": users,
         "pushes": pushes, "live": live}
    db.close()
    main._TOKEN_VERSIONS.clear()

    evidence = _token(w, REPORTER)
    r = client.post(
        f"/api/app/places/{w['place']}/photos/{w['photo']}/report",
        json={"reason": "explicit", "description": DESCRIPTION,
              "file_tokens": [evidence]}, headers=_h(w, REPORTER))
    assert r.status_code == 200, r.text
    w["case_ref"] = r.json()["case_ref"]
    w["reporter_ref"] = r.json()["conversation_ref"]
    w["evidence"] = evidence

    db = _db()
    case = db.query(main.PhotoReport).filter(
        main.PhotoReport.case_ref == w["case_ref"]).one()
    owner = db.get(main.User, users[OWNER][0])
    conv = main.SupportConversation(ref=main._opaque_ref(), user_id=owner.id,
                                    case_id=case.id, party="owner",
                                    status="Open",
                                    created_at="2026-12-06T10:00:00")
    db.add(conv)
    db.flush()
    w["owner_ref"] = conv.ref
    w["case_id"] = case.id
    main._post_support_message(db, user=owner, conversation=conv,
                               sender="support",
                               text="We're looking at a report about your photo.",
                               identity="goyo_team", author=ADMIN)
    db.close()
    yield w
    db = _db()
    _clean(db)
    db.close()


def _h(w, email):
    uid, es = w["users"][email]
    return {"Authorization":
            f"Bearer {main.create_session_token(email, 0, uid=uid, es=es)}"}


def _jpeg():
    buf = io.BytesIO()
    Image.new("RGB", (200, 150), (90, 10, 10)).save(buf, "JPEG")
    return buf.getvalue()


def _token(w, email):
    r = client.post("/api/app/support/files",
                    files={"file": ("e.jpg", _jpeg(), "image/jpeg")},
                    headers=_h(w, email))
    assert r.status_code == 200, r.text
    return r.json()["file_token"]


def _list(w, email):
    r = client.get("/api/app/support/conversations", headers=_h(w, email))
    assert r.status_code == 200, r.text
    return r.json()


def _messages(w, email, ref):
    r = client.get(f"/api/app/support/conversations/{ref}/messages",
                   headers=_h(w, email))
    assert r.status_code == 200, r.text
    return r.json()


def _post(w, email, ref, text="", file_tokens=None):
    return client.post(f"/api/app/support/conversations/{ref}/messages",
                       json={"text": text, "file_tokens": file_tokens or []},
                       headers=_h(w, email))


# Numbers that are counts or sizes, not ids.
_NOT_IDS = {"unread", "width", "height"}


def _ids_in(value):
    """Every int anywhere in a JSON value, apart from counts and sizes."""
    if isinstance(value, bool):
        return []
    if isinstance(value, int):
        return [value]
    if isinstance(value, dict):
        return [i for k, v in value.items() if k not in _NOT_IDS
                for i in _ids_in(v)]
    if isinstance(value, list):
        return [i for v in value for i in _ids_in(v)]
    return []


# ── the list ─────────────────────────────────────────────────────────────────

def test_the_reporter_sees_their_general_thread_first_then_their_case(world):
    convs = _list(world, REPORTER)["conversations"]
    assert [c["ref"] for c in convs] == ["general", world["reporter_ref"]]
    general, case = convs
    assert general["kind"] == "general" and general["case"] is None
    assert general["title"] == "GoYo Chat Support"
    assert case["kind"] == "case" and case["status"] == "Open"
    assert case["case"] == {
        "case_ref": world["case_ref"], "place_name": "Harbour Steps",
        "category_label": "Pornography or explicit content",
        "status_label": "Received", "solved": False,
        "image": "/uploads/own.jpg", "image_state": None, "role": "reporter"}
    assert case["last_from"] == "support"
    assert world["case_ref"] in case["last_text"]
    assert case["unread"] == 0, "the receipt said it already"


def test_the_owner_sees_only_their_own_conversation_and_nothing_of_the_reporter(world):
    body = _list(world, OWNER)
    refs = [c["ref"] for c in body["conversations"]]
    assert refs == ["general", world["owner_ref"]]
    assert world["reporter_ref"] not in json.dumps(body)
    owner = body["conversations"][1]
    assert owner["case"]["role"] == "owner"
    assert owner["unread"] == 1
    assert owner["title"] == "GoYo Chat Support"
    assert owner["last_text"].startswith("We're looking")
    messages = _messages(world, OWNER, world["owner_ref"])
    for blob in (json.dumps(body), json.dumps(messages)):
        for secret in (REPORTER, "sconv_reporter", DESCRIPTION,
                       world["evidence"], ADMIN, "@"):
            assert secret not in blob, secret
    assert _ids_in(body) == [] and _ids_in(messages) == []
    assert _ids_in(_list(world, REPORTER)) == []


def test_a_stranger_cannot_open_either_side(world):
    for ref in (world["reporter_ref"], world["owner_ref"]):
        r = client.get(f"/api/app/support/conversations/{ref}/messages",
                       headers=_h(world, OTHER))
        assert r.status_code == 404
        assert _post(world, OTHER, ref, "hello").status_code == 404
    assert client.get("/api/app/support/conversations").status_code == 401


# ── reading and writing ──────────────────────────────────────────────────────

def test_opening_a_conversation_marks_its_replies_read(world):
    unread = client.get(f"/api/app/support/unread/{OWNER}",
                        headers=_h(world, OWNER)).json()["unread"]
    assert unread == 1
    body = _messages(world, OWNER, world["owner_ref"])
    [m] = body["messages"]
    assert m["from"] == "support" and m["official"] is True
    assert m["sender_name"] == "GoYo Team" and m["kind"] == "text"
    assert isinstance(m["key"], str) and not m["key"].isdigit()
    assert body["conversation"]["unread"] == 0
    assert client.get(f"/api/app/support/unread/{OWNER}",
                      headers=_h(world, OWNER)).json()["unread"] == 0
    again = _messages(world, OWNER, world["owner_ref"])["messages"]
    assert again[0]["key"] == m["key"], "a message keeps its key"


def test_a_traveller_replies_with_words_and_an_image(world):
    tok = _token(world, OWNER)
    r = _post(world, OWNER, world["owner_ref"], "It is my own photo.", [tok])
    assert r.status_code == 200, r.text
    m = r.json()["message"]
    assert m["from"] == "me" and m["sender_name"] is None
    assert m["files"] == [{"ref": tok, "width": 200, "height": 150,
                           "deleted": False}]
    msgs = _messages(world, OWNER, world["owner_ref"])["messages"]
    assert [x["text"] for x in msgs][-1] == "It is my own photo."
    assert client.get(f"/api/app/support/files/{tok}",
                      headers=_h(world, OWNER)).status_code == 200
    assert client.get(f"/api/app/support/files/{tok}",
                      headers=_h(world, REPORTER)).status_code == 404
    reporter_side = json.dumps(_messages(world, REPORTER, world["reporter_ref"]))
    assert "It is my own photo." not in reporter_side and tok not in reporter_side
    db = _db()
    try:
        row = db.query(main.CaseFile).filter(main.CaseFile.ref == tok).one()
        assert row.case_id == world["case_id"] and row.message_id
    finally:
        db.close()


def test_a_message_must_say_something_and_fit(world):
    assert _post(world, REPORTER, world["reporter_ref"], "   ").status_code == 400
    assert _post(world, REPORTER, world["reporter_ref"],
                 "x" * 2001).status_code == 400
    four = [_token(world, REPORTER) for _ in range(4)]
    assert _post(world, REPORTER, world["reporter_ref"], "",
                 four).status_code == 400
    assert _post(world, REPORTER, world["reporter_ref"], "",
                 four[:3]).status_code == 200


def test_the_general_thread_is_the_old_one(world):
    assert _post(world, REPORTER, "general", "A question about coins").status_code == 200
    db = _db()
    try:
        row = db.query(main.SupportMessage).filter(
            main.SupportMessage.text == "A question about coins").one()
        assert row.conversation_id is None and row.sender == "user"
    finally:
        db.close()
    texts = [m["text"] for m in
             _messages(world, REPORTER, "general")["messages"]]
    assert texts == ["A question about coins"]


def test_an_older_build_still_reads_case_messages_marked_with_their_case(world):
    r = client.get(f"/api/app/support/messages/{OWNER}",
                   headers=_h(world, OWNER))
    assert r.status_code == 200
    [m] = r.json()["messages"]
    assert m["text"] == (f"[Report {world['case_ref']}] "
                         "We're looking at a report about your photo.")


# ── telling the traveller ────────────────────────────────────────────────────

def test_a_support_message_rings_the_bell_once_per_conversation_and_pushes(world):
    assert world["pushes"] == [([OWNER], "support", {
        "title": "GoYo Team", "ref": world["owner_ref"]})]
    assert world["live"] == [(OWNER, {"type": "support",
                                      "ref": world["owner_ref"]})]
    db = _db()
    owner = db.get(main.User, world["users"][OWNER][0])
    conv = db.query(main.SupportConversation).filter(
        main.SupportConversation.ref == world["owner_ref"]).one()
    main._post_support_message(db, user=owner, conversation=conv,
                               sender="support", text="One more thing.",
                               author=ADMIN)
    db.close()
    bell = client.get(f"/api/connect/notifications/{OWNER}",
                      headers=_h(world, OWNER)).json()["notifications"]
    support = [n for n in bell if n["payload"].get("kind") == "support_message"]
    assert len(support) == 1, "refreshed, not repeated, while unseen"
    assert support[0]["type"] == "admin"
    assert support[0]["payload"] == {
        "title": "GoYo Chat Support", "body": "Sent you a message.",
        "kind": "support_message", "ref": world["owner_ref"]}
    assert world["pushes"][-1] == ([OWNER], "support", {
        "title": "GoYo Chat Support", "ref": world["owner_ref"]})


def test_no_bell_row_for_someone_who_turned_in_app_notices_off(world):
    db = _db()
    owner = db.get(main.User, world["users"][OWNER][0])
    owner.notif_in_app = False
    db.query(main.ConnectNotification).filter(
        main.ConnectNotification.user_email == OWNER).delete()
    db.commit()
    main._post_support_message(db, user=owner, conversation=None,
                               sender="support", text="Hello", author=ADMIN)
    db.close()
    db = _db()
    try:
        assert db.query(main.ConnectNotification).filter(
            main.ConnectNotification.user_email == OWNER).count() == 0
    finally:
        db.close()
    assert world["pushes"][-1] == ([OWNER], "support", {
        "title": "GoYo Chat Support", "ref": "general"})


def test_a_travellers_own_message_tells_nobody(world):
    before = len(world["pushes"])
    assert _post(world, REPORTER, world["reporter_ref"], "Any news?").status_code == 200
    assert len(world["pushes"]) == before


# ── what the reporter may see of the photo ───────────────────────────────────

def test_a_hidden_photo_is_hidden_from_the_reporter_but_not_its_owner(world):
    db = _db()
    db.get(main.VisitPhoto, world["photo"]).moderation_status = "hidden"
    db.commit()
    db.close()
    rep = _list(world, REPORTER)["conversations"][1]["case"]
    assert (rep["image"], rep["image_state"]) == (None, "hidden")
    own = _list(world, OWNER)["conversations"][1]["case"]
    assert (own["image"], own["image_state"]) == ("/uploads/own.jpg", "hidden")


def test_a_deleted_photo_reads_as_removed(world):
    db = _db()
    db.query(main.PhotoReport).filter(
        main.PhotoReport.id == world["case_id"]).update(
        {main.PhotoReport.photo_id: None})
    db.commit()
    db.close()
    rep = _list(world, REPORTER)["conversations"][1]["case"]
    assert (rep["image"], rep["image_state"]) == (None, "removed")


# ── appeals from a case ──────────────────────────────────────────────────────

def _action(w, kind="photos_restricted", case_id=None):
    db = _db()
    try:
        a = main.ModerationAction(
            subject_email=OWNER, kind=kind, category="photo_report",
            reason="Your photo showed explicit content.", actor=ADMIN,
            created_at=main._iso_now(), case_id=case_id or w["case_id"])
        db.add(a)
        db.commit()
        return a.id
    finally:
        db.close()


def test_the_owner_appeals_the_action_taken_in_their_case(world):
    _action(world)
    own = _list(world, OWNER)["conversations"][1]["case"]
    assert own["action"]["reason"] == "Your photo showed explicit content."
    assert own["action"]["can_appeal"] is True
    path = f"/api/app/support/conversations/{world['owner_ref']}/appeal"
    r = client.post(path, json={"text": "It was a museum statue."},
                    headers=_h(world, OWNER))
    assert r.status_code == 200, r.text
    assert r.json() == {"status": "Open"}
    assert client.post(path, json={"text": "Again"},
                       headers=_h(world, OWNER)).status_code == 409
    own = _list(world, OWNER)["conversations"][1]["case"]
    assert own["action"]["can_appeal"] is False
    assert own["action"]["appeal_status"] == "Open"


def test_only_the_owner_side_with_an_action_can_appeal(world):
    path = f"/api/app/support/conversations/{world['owner_ref']}/appeal"
    assert client.post(path, json={"text": "Why?"},
                       headers=_h(world, OWNER)).status_code == 404
    _action(world)
    rep = f"/api/app/support/conversations/{world['reporter_ref']}/appeal"
    assert client.post(rep, json={"text": "Why?"},
                       headers=_h(world, REPORTER)).status_code == 404
    assert "action" not in _list(world, REPORTER)["conversations"][1]["case"]
