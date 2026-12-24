"""The admin bell: what wants attention, and what is new since you looked.

Two routes. GET /api/admin/attention answers every figure the caller's own
role could act on, and POST /api/admin/attention/seen records where their
bell was last read.

What these mostly pin is arithmetic honesty. A bell is the panel's only
at-a-glance signal, so the failures that matter are the quiet ones: a count
that reads zero because nobody may ask, a case counted twice because two
filters overlap, and a whole backlog announced as new the first time an admin
opens it.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_bell.db")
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

SUPER = "bell_super@x.com"
MOD = "bell_mod@x.com"
AGENT = "bell_agent@x.com"
RO = "bell_ro@x.com"
TRAVELLER = "bell_traveller@x.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _db():
    return main.SessionLocal()


def _h(email):
    return {"Authorization":
            f"Bearer {main.create_session_token(email, amr='otp')}"}


def _wipe(db):
    for model in (main.AdminBellSeen, main.PhotoReport, main.AppFeedback,
                  main.DeletionRequest, main.SupportMessage, main.AuditLog,
                  main.VisitPhoto, main.SafetyReport, main.ModerationAppeal):
        db.query(model).delete()
    db.commit()


@pytest.fixture
def world():
    """Four admins, one traveller, and an empty slate of everything counted."""
    db = _db()
    _wipe(db)
    for email, role in ((SUPER, None), (MOD, "moderator"),
                        (AGENT, "support_agent"), (RO, "read_only")):
        if not db.query(main.User).filter(main.User.email == email).first():
            db.add(main.User(user_name=email.split("@")[0], email=email,
                             password="x", role="Admin", status="Active",
                             joined="2026-01-01", admin_role=role))
    if not db.query(main.User).filter(main.User.email == TRAVELLER).first():
        db.add(main.User(user_name="bell_traveller", email=TRAVELLER,
                         password="x", role="User", status="Active",
                         joined="2026-01-01"))
    db.commit()
    db.close()
    yield
    db = _db()
    _wipe(db)
    db.close()


def _bell(email=SUPER):
    r = client.get("/api/admin/attention", headers=_h(email))
    assert r.status_code == 200, r.text
    return r.json()


def _seen(email=SUPER):
    r = client.post("/api/admin/attention/seen", headers=_h(email))
    assert r.status_code == 200, r.text
    return r.json()


def _case(status="New", priority="Normal", photo_id=None):
    db = _db()
    # reporter_id is NOT NULL: a case is always somebody's report.
    reporter = db.query(main.User).filter(main.User.email == TRAVELLER).one()
    row = main.PhotoReport(place_name="Blue Lagoon", reason="nudity",
                           created_at="2026-12-01T00:00:00",
                           reporter_id=reporter.id,
                           status=status, priority=priority,
                           photo_id=photo_id,
                           case_ref=main._new_case_ref(db))
    db.add(row)
    db.commit()
    rid = row.id
    db.close()
    return rid


def _feedback(status="New"):
    db = _db()
    row = main.AppFeedback(install_id="i", kind="bug", text="it broke",
                           app_version="1.0.5", platform="android",
                           created_at="2026-12-01T00:00:00", status=status)
    db.add(row)
    db.commit()
    rid = row.id
    db.close()
    return rid


def _deletion(status="Pending"):
    db = _db()
    row = main.DeletionRequest(user_name="someone", email="x@x.com",
                               reason="r", date="2026-12-01", status=status)
    db.add(row)
    db.commit()
    rid = row.id
    db.close()
    return rid


def _signup():
    db = _db()
    row = main.AuditLog(created_at="2026-12-01T00:00:00", actor="x@x.com",
                        action="signup_completed", severity="info")
    db.add(row)
    db.commit()
    rid = row.id
    db.close()
    return rid


def _unread_support():
    db = _db()
    db.add(main.SupportMessage(user_email=TRAVELLER, sender="user",
                               text="are you there?", read=False,
                               created_at="2026-12-01T00:00:00"))
    db.commit()
    db.close()


# ── who is told what ─────────────────────────────────────────────────────────

ALL_GROUPS = {"cases", "support", "photos", "travellers", "feedback",
              "deletions", "reports", "appeals"}

VISIBLE = {
    SUPER: ALL_GROUPS,
    RO: ALL_GROUPS,
    MOD: {"cases", "support", "photos", "reports", "appeals"},
    AGENT: {"cases", "support"},
}


@pytest.mark.parametrize("email", sorted(VISIBLE))
def test_a_role_is_told_only_what_it_could_open(world, email):
    """A row an admin cannot click is worse than no row.

    admin_roles._RULES grants whole AREAS, so a Moderator sent to
    /api/admin/stats collects a 403. Telling their bell about travellers
    would promise a page that cannot load.
    """
    body = _bell(email)
    assert ALL_GROUPS & set(body) == VISIBLE[email]


def test_a_group_a_role_may_not_see_is_absent_and_not_zero(world):
    """Zero is a measurement. "This admin may not ask" is not one, and the
    two must not arrive looking the same."""
    _feedback()
    _deletion()
    assert _bell(AGENT).get("feedback") is None
    assert _bell(AGENT).get("deletions") is None
    assert _bell(SUPER)["feedback"]["new"] == 1


# ── the arithmetic ───────────────────────────────────────────────────────────

def test_a_case_that_is_new_and_urgent_at_once_is_counted_once(world):
    """The bug /api/admin/cases/attention exists to avoid, which the bell
    must not reintroduce: "New" is not a solved status, so one case passes
    both filters and summing them counts it twice. Reachable from the panel
    itself -- a reason's default_priority can be Urgent."""
    _case(status="New", priority="Urgent")
    cases = _bell()["cases"]
    assert (cases["new"], cases["urgent"]) == (1, 1)
    assert cases["total"] == 1


def test_the_dot_counts_work_and_leaves_travellers_out(world):
    """A signup is not a task. Counting it would mean a dot that never
    clears because the app is growing, and a number always on the bell says
    nothing at all.

    The bell is opened first on purpose: with no mark there is no
    `since_seen` to count, so a dot that wrongly added one would look
    innocent here. The figure has to exist before its absence from the dot
    proves anything.
    """
    _seen()
    before = _bell()
    assert before["travellers"]["since_seen"] == 0

    _signup()
    _signup()
    grown = _bell()
    assert grown["travellers"]["since_seen"] == 2
    assert grown["dot"] == before["dot"]          # two travellers, no work

    _case()
    assert _bell()["dot"] == before["dot"] + 1    # one case, one more task


def test_unread_support_counts_conversations_waiting(world):
    _unread_support()
    assert _bell()["support"]["unread"] == 1


# ── the watermark ────────────────────────────────────────────────────────────

def test_before_the_bell_is_ever_opened_nothing_is_called_new(world):
    """The whole history is not news. With no mark the honest answer is that
    we cannot say, which is an absent figure -- not zero, and certainly not
    the size of the table."""
    _case()
    _signup()
    body = _bell()
    assert "since_seen" not in body["cases"]
    assert "since_seen" not in body["travellers"]
    assert body["seen_at"] is None


def test_opening_the_bell_makes_everything_seen(world):
    """The look is recorded, and the next read of the bell says nothing is new.

    The FIRST open answers with no since_seen at all, and no seen_at: it is
    measured against the previous look, and there has not been one. Zero
    would claim a comparison nobody could make.
    """
    _case()
    _signup()
    _feedback()
    _deletion()
    first = _seen()
    assert "since_seen" not in first["cases"]
    assert "since_seen" not in first["travellers"]
    assert first["seen_at"] is None

    after = _bell()
    assert after["cases"]["since_seen"] == 0
    assert after["travellers"]["since_seen"] == 0
    assert after["feedback"]["since_seen"] == 0
    assert after["deletions"]["since_seen"] == 0
    assert after["seen_at"] is not None


def test_opening_the_bell_answers_what_arrived_since_the_previous_look(world):
    """The defect this route existed with for one commit.

    Opening the bell is what marks it seen, so the panel renders the POST's
    own answer -- and if that answer is measured against the mark the route
    has just written, every since_seen is zero by construction and the "n
    new" annotation an admin came to read is unreachable.

    Four kinds, because each reads a different column and a copy-paste slip
    would move only one of them.
    """
    _seen()                       # a first look, so there is a mark to beat
    _case()
    _case()
    _feedback()
    _signup()
    _deletion()

    body = _seen()
    assert body["cases"]["since_seen"] == 2
    assert body["feedback"]["since_seen"] == 1
    assert body["travellers"]["since_seen"] == 1
    assert body["deletions"]["since_seen"] == 1
    # And the label it is read against is the PREVIOUS look, not this one --
    # "2 new since 14:20", not "2 new since just now".
    assert body["seen_at"] is not None

    # The look still landed: nothing is new on the next read.
    assert _bell()["cases"]["since_seen"] == 0


def test_the_second_look_does_not_re_announce_the_first(world):
    """Two opens with nothing in between answer zero, not the same news
    twice. A snapshot taken after the write would be indistinguishable from
    one taken before it here, which is why the test above exists too."""
    _case()
    _seen()
    assert _seen()["cases"]["since_seen"] == 0


def test_what_arrives_after_the_look_is_new(world):
    _case()
    _seen()
    _case()
    _case()
    _signup()
    body = _bell()
    assert body["cases"]["since_seen"] == 2
    assert body["travellers"]["since_seen"] == 1
    # The queue itself is all three, not the two that are new: a backlog does
    # not shrink because somebody glanced at a bell.
    assert body["cases"]["new"] == 3


def test_one_admin_looking_does_not_mark_anothers_bell(world):
    """Two admins working the same backlog each have their own idea of what
    they have already seen.

    Both open the bell, at different moments, with a case in between. A
    `seen` that wrote to whichever row it found rather than this admin's own
    would give them both the second answer -- and it would look right for as
    long as only one admin had ever opened it.
    """
    _case()
    _seen(SUPER)
    assert "since_seen" not in _bell(RO)["cases"]    # RO has still not looked

    _case()
    _seen(RO)
    _case()

    assert _bell(SUPER)["cases"]["since_seen"] == 2  # the two after SUPER
    assert _bell(RO)["cases"]["since_seen"] == 1     # the one after RO


def test_unread_support_is_never_marked_seen(world):
    """Unread already means nobody has answered them, and it clears on the
    reply. Marking it because an admin glanced at a bell would lose the one
    signal that says a traveller is waiting."""
    _unread_support()
    _seen()
    assert _bell()["support"]["unread"] == 1

# ── "n new" is about the queue it is printed beside ──────────────────────────

def _photo(status=None):
    db = _db()
    owner = db.query(main.User).filter(main.User.email == TRAVELLER).one()
    row = main.VisitPhoto(user_id=owner.id, user_email=TRAVELLER,
                          image_url="uploads/bell.jpg",
                          created_at="2026-12-01T00:00:00",
                          moderation_status=status)
    db.add(row)
    db.commit()
    pid = row.id
    db.close()
    return pid


def test_a_photo_that_passed_its_check_is_not_new_to_review(world):
    """Most uploads never wait for anyone. Counting them all read as "1
    photo waiting for review, 4 new" with nothing new waiting."""
    _photo("pending")
    _seen()
    _photo("approved")
    _photo("approved")
    _photo(None)
    assert _bell()["photos"] == {"waiting": 1, "since_seen": 0}
    _photo("pending")
    assert _bell()["photos"] == {"waiting": 2, "since_seen": 1}


def test_what_a_colleague_already_dealt_with_is_not_new(world):
    """The suffix can never be larger than the number it is printed beside."""
    _seen()
    _case()
    _case(status="Resolved")
    _feedback()
    _feedback(status="Fixed")
    _deletion()
    _deletion(status="Completed")
    body = _bell()
    assert (body["cases"]["new"], body["cases"]["since_seen"]) == (1, 1)
    assert body["feedback"] == {"new": 1, "since_seen": 1}
    assert body["deletions"] == {"pending": 1, "since_seen": 1}


def test_one_reported_photo_is_one_item_of_work(world):
    """Its case carries the photo's decision, so the photo is not a second
    item -- not even when its reports are what is holding it."""
    _case(photo_id=_photo("approved"))
    _case(photo_id=_photo("pending"))
    body = _bell()
    assert body["cases"]["new"] == 2
    assert body["photos"]["waiting"] == 0
    assert body["dot"] == 2
    _photo("pending")                      # held, and nobody's case
    assert _bell()["dot"] == 3


@pytest.mark.parametrize("email", [SUPER, MOD, AGENT, RO])
def test_the_dot_is_the_inbox_count_and_the_pages_outside_it(world, email):
    """The bell opens the inbox. Two ways of counting the same work would
    show an admin a 5 that opens a list of 4."""
    _case()
    _case(status="Under Review")
    _unread_support()
    _photo("pending")
    _safety_report()
    _appeal(1)
    _feedback()
    _deletion()
    r = client.get("/api/admin/inbox", headers=_h(email))
    assert r.status_code == 200, r.text
    body = _bell(email)
    outside = (body.get("feedback", {}).get("new", 0)
               + body.get("deletions", {}).get("pending", 0))
    assert body["dot"] == r.json()["todo"] + outside
    assert r.json()["todo"] == len(r.json()["items"]) == {
        SUPER: 5, RO: 5, MOD: 5, AGENT: 2}[email]


def test_the_time_of_the_look_says_which_zone_it_is_in(world):
    """A browser reads a bare timestamp as local, so an admin in India was
    told 04:10 for a look at 09:40."""
    _seen()
    stamp = main.datetime.fromisoformat(_bell()["seen_at"])
    assert stamp.utcoffset() == main.timedelta(0)


def test_two_first_looks_at_once_both_answer(world, monkeypatch):
    """Two tabs, neither finding a mark. The loser's insert hits the primary
    key, and must still get its figures rather than a 500."""
    _case()
    real = main._attention_counts

    def overtaken(db, role, mark):
        out = real(db, role, mark)
        other = _db()
        uid = other.query(main.User.id).filter(main.User.email == SUPER).scalar()
        other.add(main.AdminBellSeen(user_id=uid, last_case_id=0))
        other.commit()
        other.close()
        return out

    monkeypatch.setattr(main, "_attention_counts", overtaken)
    assert _seen()["cases"]["new"] == 1

# ── Safety: reports about people, and appeals ────────────────────────────────

def _safety_report(status="Open"):
    db = _db()
    db.add(main.SafetyReport(source="connect", reporter_email=TRAVELLER,
                             reported_email="other@x.com", reason="harassment",
                             created_at="2026-12-01T00:00:00", status=status))
    db.commit()
    db.close()


def _appeal(action_id, status="Open"):
    db = _db()
    db.add(main.ModerationAppeal(action_id=action_id, user_email=TRAVELLER,
                                 text="please look again", status=status,
                                 created_at="2026-12-01T00:00:00"))
    db.commit()
    db.close()


def test_a_report_about_a_person_is_work_waiting(world):
    _safety_report()
    _safety_report("Under review")          # somebody already has it
    _safety_report("Dismissed")
    body = _bell(MOD)
    assert body["reports"] == {"open": 1}
    assert body["dot"] == 1


def test_an_appeal_is_work_until_it_is_decided(world):
    _appeal(1)
    _appeal(2, "Upheld")
    body = _bell(MOD)
    assert body["appeals"] == {"open": 1}
    assert body["dot"] == 1


def test_new_reports_and_appeals_are_told_apart(world):
    """Two marks: reading one off the other's would only show once the two
    tables had different numbers of rows, so they do here."""
    _safety_report()
    _safety_report()
    _safety_report()
    _appeal(1)
    _seen(MOD)
    _safety_report()
    _safety_report("Dismissed")
    _appeal(2)
    _appeal(3)
    body = _seen(MOD)
    assert body["reports"] == {"open": 4, "since_seen": 1}
    assert body["appeals"] == {"open": 3, "since_seen": 2}
    assert _bell(MOD)["reports"]["since_seen"] == 0
    assert _bell(MOD)["appeals"]["since_seen"] == 0
