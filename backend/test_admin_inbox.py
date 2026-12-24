"""GET /api/admin/inbox: one list over every kind of work, and the saved
replies its reply box offers.

What can go quietly wrong is an item an admin should have seen and did not:
one left out, one sorted under a page of finished work, or one kind hidden
from a role that works it. The reverse matters as much -- a role must not
learn of work it may not open.
"""
import os
import sys
from datetime import datetime, timedelta, timezone

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_inbox.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _var in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
             "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
             "GOYO_R2_PUBLIC_BASE", "GOYO_RESEND_API_KEY"):
    os.environ[_var] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

SUPER, MOD = "inbox_super@x.com", "inbox_mod@x.com"
AGENT, RO = "inbox_agent@x.com", "inbox_ro@x.com"
MIRA, ARUN = "inbox_mira@x.com", "inbox_arun@x.com"
T0 = datetime(2026, 12, 1, 12, 0, 0)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _at(minutes):
    return (T0 + timedelta(minutes=minutes)).isoformat()


def _h(email):
    return {"Authorization":
            f"Bearer {main.create_session_token(email, amr='otp')}"}


def _add(row):
    db = main.SessionLocal()
    db.add(row)
    db.commit()
    rid = getattr(row, "id", None)
    db.close()
    return rid


def _uid(email):
    db = main.SessionLocal()
    uid = db.query(main.User.id).filter(main.User.email == email).scalar()
    db.close()
    return uid


@pytest.fixture(autouse=True)
def world():
    db = main.SessionLocal()
    for model in (main.SupportMessage, main.SupportThread,
                  main.SupportConversation, main.PhotoReport, main.VisitPhoto,
                  main.SafetyReport, main.ModerationAppeal,
                  main.ModerationAction, main.SupportSavedReply):
        db.query(model).delete()
    for email, role in ((SUPER, None), (MOD, "moderator"),
                        (AGENT, "support_agent"), (RO, "read_only")):
        if not db.query(main.User).filter(main.User.email == email).first():
            db.add(main.User(user_name=email.split("@")[0], email=email,
                             password="x", role="Admin", status="Active",
                             joined="2026-01-01", admin_role=role))
    for email, name in ((MIRA, "Mira"), (ARUN, "Arun")):
        if not db.query(main.User).filter(main.User.email == email).first():
            db.add(main.User(user_name=name, email=email, password="x",
                             role="User", status="Active", joined="2026-01-01"))
    db.commit()
    db.close()
    yield


def _inbox(who=SUPER, **params):
    r = client.get("/api/admin/inbox", headers=_h(who), params=params)
    assert r.status_code == 200, r.text
    return r.json()


def _titles(body):
    return [i["title"] for i in body["items"]]


def _message(email=MIRA, at=0, read=False, sender="user", text="hello",
             conversation_id=None):
    return _add(main.SupportMessage(
        user_email=email, sender=sender, text=text, read=read,
        created_at=_at(at), conversation_id=conversation_id))


def _thread(email=MIRA, **kw):
    return _add(main.SupportThread(user_email=email, **kw))


_ref = iter(range(100000, 999999))


def _case(place="Blue Lagoon", at=0, status="New", priority="Normal", **kw):
    return _add(main.PhotoReport(
        place_name=place, reason="spam", created_at=_at(at), status=status,
        priority=priority, reporter_id=_uid(MIRA),
        case_ref=f"GY-{next(_ref)}", **kw))


def _case_unread(case_id, at, party="reporter"):
    conv = _add(main.SupportConversation(
        ref=f"c{next(_ref)}", user_id=_uid(MIRA), case_id=case_id, party=party,
        status="Open", created_at=_at(0)))
    _message(at=at, conversation_id=conv)


def _report(reason="harassment", at=0, status="Open", **kw):
    return _add(main.SafetyReport(
        source="connect", reporter_email=MIRA, reported_email=ARUN,
        reason=reason, created_at=_at(at), status=status, **kw))


def _appeal(at=0, status="Open", email=ARUN):
    action = _add(main.ModerationAction(
        subject_email=email, kind="warning", category="spam",
        reason="Please stop doing that", actor=SUPER, created_at=_at(0)))
    return _add(main.ModerationAppeal(
        action_id=action, user_email=email, text="look again", status=status,
        created_at=_at(at)))


def _photo(at=0, status="pending"):
    return _add(main.VisitPhoto(
        user_id=_uid(ARUN), user_email=ARUN, image_url="uploads/x.jpg",
        created_at=_at(at), moderation_status=status))


# ── the order ────────────────────────────────────────────────────────────────

def test_to_do_is_urgent_first_and_then_the_longest_wait():
    _message(at=30)
    _case("Waiting case", at=10)
    _report(at=20)
    _appeal(at=5)
    _case("Urgent case", at=40, priority="Urgent")
    body = _inbox()
    assert [(i["kind"], i["urgent"]) for i in body["items"]] == [
        ("case", True), ("appeal", False), ("case", False),
        ("report", False), ("message", False)]
    assert _titles(body)[0] == "Urgent case"
    assert body["total"] == body["todo"] == 5


def test_work_in_hand_comes_after_waiting_work_latest_first():
    _case("Old, in hand", at=1, status="Under Review", updated_at=_at(1))
    _case("New", at=50)
    _case("Touched just now", at=2, status="Under Review", updated_at=_at(60))
    assert _titles(_inbox(view="reports")) == [
        "New", "Touched just now", "Old, in hand"]
    assert _titles(_inbox()) == ["New"]          # nobody is owed the others


def test_a_wait_is_measured_from_the_first_unanswered_message():
    _message(at=0, read=True)
    _message(at=10)
    _message(at=90)
    item = _inbox()["items"][0]
    assert item["unread"] == 2
    assert item["since"] == main._aware_iso(_at(10), utc=False)
    assert item["line"] == "hello"


class _AwayFromUtc(datetime):
    """The server's clock, were the server in India. CI and the live server
    are both UTC, where every way of getting this wrong looks right."""
    def astimezone(self, tz=None):
        if self.tzinfo is None:
            self = self.replace(tzinfo=timezone(timedelta(hours=5, minutes=30)))
        return super().astimezone(tz)


def test_times_carry_a_zone_whichever_clock_wrote_them(monkeypatch):
    """Cases and photos are written with utcnow(), the rest with now()."""
    _case(at=0)
    _case_unread(_case("Written to", at=0), at=0)
    _photo(at=0)
    _message(at=0)
    _report(at=0)
    _appeal(at=0)
    monkeypatch.setattr(main, "datetime", _AwayFromUtc)
    got = {i["title"] if i["kind"] == "case" else i["kind"]: i["since"]
           for i in _inbox()["items"]}
    utc, local = _at(0) + "+00:00", _at(-330) + "+00:00"
    assert got == {"Blue Lagoon": utc, "photo": utc, "message": local,
                   "report": local, "appeal": local,
                   # The unread message is what it waits on, so its clock.
                   "Written to": local}
    assert main._aware_iso("not a date", utc=True) is None


def test_the_latest_work_in_hand_is_on_the_first_page(monkeypatch):
    monkeypatch.setattr(main, "INBOX_PAGE_SIZE", 1)
    for n in range(3):
        _case(f"Case {n}", status="Under Review", updated_at=_at(n))
    assert _titles(_inbox(view="reports")) == ["Case 2"]


def test_pages_neither_repeat_nor_skip(monkeypatch):
    monkeypatch.setattr(main, "INBOX_PAGE_SIZE", 3)
    for n in range(4):
        _case(f"Case {n}", at=n * 10)
        _report(f"Report {n}", at=n * 10 + 5)
    seen = [t for page in (1, 2, 3) for t in _titles(_inbox(page=page))]
    assert seen == [f"{w} {n}" for n in range(4) for w in ("Case", "Report")]


# ── what counts as waiting ───────────────────────────────────────────────────

def test_a_case_needs_us_again_when_its_traveller_writes():
    waiting = _case("Asked again", status="Awaiting More Information", at=0)
    _case("Still waiting on them", status="Awaiting More Information", at=1)
    _case_unread(waiting, at=70)
    body = _inbox()
    assert _titles(body) == ["Asked again"]
    assert body["items"][0]["unread"] == 1
    assert body["items"][0]["since"] == main._aware_iso(_at(70), utc=False)


def test_an_answered_thread_leaves_to_do_and_stays_in_messages():
    _message(at=0, read=True)
    _message(at=5, sender="support", read=False)      # ours, not theirs
    assert _inbox()["items"] == []
    assert _titles(_inbox(view="messages")) == ["Mira"]


def test_a_resolved_thread_comes_back_when_they_write_again():
    _thread(status="Resolved")
    _message(at=0, read=True)
    assert _inbox(view="messages")["items"] == []
    assert _titles(_inbox(view="messages", state="done")) == ["Mira"]
    _message(at=9)
    assert _titles(_inbox()) == ["Mira"]
    assert _inbox(view="messages", state="done")["items"] == []


def _patch(url, **body):
    r = client.patch(url, headers=_h(SUPER), json=body)
    assert r.status_code == 200, r.text
    return r.json()


def test_resolving_a_thread_settles_what_the_admin_had_read_and_no_more():
    """A "Thank you!" needs no reply. One that lands while the button is being
    pressed was never read by anyone."""
    read = _message(at=1, text="Thank you!")
    late = _message(at=2, text="Oh, one more thing")
    _message(ARUN, at=0)
    _patch(f"/api/admin/support/{MIRA}", status="Resolved", read_to=read)
    waiting = {i["title"]: i["unread"] for i in _inbox()["items"]}
    assert waiting == {"Mira": 1, "Arun": 1}
    _patch(f"/api/admin/support/{MIRA}", status="Resolved", read_to=late)
    assert _titles(_inbox()) == ["Arun"]
    assert _titles(_inbox(view="messages", state="done")) == ["Mira"]


def test_resolving_a_thread_touches_nobody_elses_and_none_of_their_cases():
    _message(ARUN, at=0)
    _case_unread(_case("Their case", status="Under Review"), at=1)
    _message(at=2)
    _patch(f"/api/admin/support/{MIRA}", status="Resolved", read_to=10 ** 9)
    assert set(_titles(_inbox())) == {"Arun", "Their case"}


@pytest.mark.parametrize("body", [
    {"assignee_email": SUPER, "read_to": 10 ** 9},
    {"status": "Open", "read_to": 10 ** 9},
    {"status": "Resolved"}])          # a panel from before this
def test_nothing_else_settles_a_message(body):
    _message(at=1)
    _patch(f"/api/admin/support/{MIRA}", **body)
    assert _titles(_inbox()) == ["Mira"]


def test_solving_a_case_settles_both_of_its_conversations_only():
    case, other = _case("This one"), _case("Another", status="Resolved")
    _case_unread(case, at=1)
    _case_unread(case, at=2, party="owner")
    _case_unread(other, at=3)
    _patch(f"/api/admin/cases/{case}", status="Under Review", read_to=10 ** 9)
    assert _inbox(q="This one")["items"][0]["unread"] == 2     # not solved yet
    _patch(f"/api/admin/cases/{case}", status="Resolved", read_to=10 ** 9)
    assert _titles(_inbox()) == ["Another"]
    # Written to after it was solved: read, and still solved.
    _patch(f"/api/admin/cases/{other}", status="Resolved", read_to=10 ** 9)
    assert _inbox()["items"] == []


def test_a_case_conversation_is_its_case_and_never_a_message_as_well():
    _case_unread(_case(), at=3)
    assert [i["kind"] for i in _inbox()["items"]] == ["case"]


def test_only_photos_nobody_reported_are_held_photos():
    _photo()
    _photo(status="approved")
    _case(photo_id=_photo())
    assert [i["kind"] for i in _inbox(view="photos")["items"]] == ["photo"]
    item = _inbox(view="photos")["items"][0]
    assert item["photo"]["image_url"] == "uploads/x.jpg"


def test_finished_work_is_in_done_and_nowhere_else():
    _case("Solved", status="Resolved")
    _report("Dismissed one", status="Dismissed")
    _appeal(status="Upheld")
    assert _inbox()["items"] == _inbox(view="reports")["items"] == []
    done = _inbox(view="reports", state="done")
    assert {i["kind"] for i in done["items"]} == {"case", "report", "appeal"}
    assert not any(i["waiting"] for i in done["items"])


def test_mine_is_what_this_admin_was_given():
    _message(at=0)
    _thread(assignee_email=SUPER)
    _case("Mine", assignee_email=SUPER.upper(), status="Under Review")
    _case("Theirs", assignee_email=MOD)
    _report("My report", assigned_to=SUPER)
    assert set(_titles(_inbox(view="mine"))) == {"Mira", "Mine", "My report"}
    assert _titles(_inbox(MOD, view="mine")) == ["Theirs"]


# ── who may see what ─────────────────────────────────────────────────────────

@pytest.mark.parametrize("who,kinds", [
    (SUPER, {"message", "case", "report", "appeal", "photo"}),
    (RO, {"message", "case", "report", "appeal", "photo"}),
    (MOD, {"message", "case", "report", "appeal", "photo"}),
    (AGENT, {"message", "case"})])
def test_a_role_sees_only_the_work_it_could_open(who, kinds):
    _message()
    _case()
    _report()
    _appeal()
    _photo()
    body = _inbox(who)
    assert {i["kind"] for i in body["items"]} == kinds
    assert body["todo"] == body["total"] == len(kinds)
    # Nor by asking for a kind by name.
    asked = _inbox(who, kind="report")
    assert len(asked["items"]) == asked["total"] == int("report" in kinds)


def test_travellers_and_strangers_get_nothing():
    assert client.get("/api/admin/inbox").status_code == 401
    assert client.get("/api/admin/inbox",
                      headers=_h(MIRA)).status_code in (401, 403)


# ── finding one ──────────────────────────────────────────────────────────────

def test_search_finds_a_name_a_reference_and_a_place():
    _message()
    _message(ARUN)
    cid = _case("Fort Kochi")
    db = main.SessionLocal()
    ref = db.get(main.PhotoReport, cid).case_ref
    db.close()
    assert set(_titles(_inbox(q="mira"))) == {"Mira", "Fort Kochi"}
    assert _titles(_inbox(q=ref.lower())) == ["Fort Kochi"]
    assert _titles(_inbox(q=f"#{cid}")) == ["Fort Kochi"]
    assert _titles(_inbox(q="kochi")) == ["Fort Kochi"]
    # A wildcard is a character here, not a way to match everything.
    assert _titles(_inbox(q="%")) == []


def test_searching_never_says_who_filed_a_report():
    _report()
    assert _inbox(kind="report", q="inbox_arun")["total"] == 1
    assert _inbox(kind="report", q="inbox_mira")["total"] == 0


@pytest.mark.parametrize("bad", [
    {"view": "everything"}, {"state": "closed"}, {"kind": "place"}])
def test_an_unknown_filter_is_refused_and_not_read_as_empty(bad):
    r = client.get("/api/admin/inbox", headers=_h(SUPER), params=bad)
    assert r.status_code == 400


# ── saved replies ────────────────────────────────────────────────────────────

URL = "/api/admin/saved-replies"


def test_a_super_admin_keeps_saved_replies_and_every_role_reads_them():
    made = client.post(URL, headers=_h(SUPER), json={
        "title": "Date of birth", "text": "Hi {name}, what is the right date?"})
    assert made.status_code == 200, made.text
    rid = made.json()["reply"]["id"]
    client.post(URL, headers=_h(SUPER), json={"title": "Solved", "text": "Bye"})
    client.patch(f"{URL}/{rid}", headers=_h(SUPER), json={"sort_order": 9})
    for who in (SUPER, MOD, AGENT, RO):
        r = client.get(URL, headers=_h(who))
        assert [i["title"] for i in r.json()["replies"]] == [
            "Solved", "Date of birth"]
    # {name} is kept as written: the panel fills it in.
    assert "{name}" in r.json()["replies"][1]["text"]
    assert client.delete(f"{URL}/{rid}", headers=_h(SUPER)).status_code == 200
    assert client.delete(f"{URL}/{rid}", headers=_h(SUPER)).status_code == 404


@pytest.mark.parametrize("who", [MOD, AGENT, RO])
def test_nobody_else_may_change_them(who):
    rid = _add(main.SupportSavedReply(title="Kept", text="As it is"))
    body = {"title": "Changed", "text": "Changed"}
    assert client.post(URL, headers=_h(who), json=body).status_code == 403
    assert client.patch(f"{URL}/{rid}", headers=_h(who),
                        json=body).status_code == 403
    assert client.delete(f"{URL}/{rid}", headers=_h(who)).status_code == 403
    r = client.get(URL, headers=_h(SUPER)).json()["replies"]
    assert [(i["title"], i["text"]) for i in r] == [("Kept", "As it is")]


@pytest.mark.parametrize("body", [
    {"title": "No words", "text": "   "}, {"title": "", "text": "words"},
    {"title": "Too long", "text": "x" * 2001}])
def test_a_reply_that_could_not_be_sent_is_not_saved(body):
    assert client.post(URL, headers=_h(SUPER), json=body).status_code == 400
    assert client.get(URL, headers=_h(SUPER)).json()["replies"] == []


def test_there_is_a_most(monkeypatch):
    monkeypatch.setattr(main, "SAVED_REPLY_MAX", 1)
    body = {"title": "One", "text": "words"}
    assert client.post(URL, headers=_h(SUPER), json=body).status_code == 200
    assert client.post(URL, headers=_h(SUPER), json=body).status_code == 400
