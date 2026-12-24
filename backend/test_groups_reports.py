"""Reporting a message in a group, or a group's name or photo, and what a
moderator can then do to the group.

What it has to hold: the evidence is what the server itself has stored, so
nobody can put words in another person's mouth; a report is about whoever wrote
the thing or set it; nobody in the group learns of it, and trying numbers or
refs tells an outsider nothing; and a report that was not saved is never
answered as if it had been.

The people, groups and requests are made with the helpers of test_groups_api.py.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import json
import logging
import os
import sys
import uuid
from types import SimpleNamespace

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_groups_reports.db")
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
from sqlalchemy import event  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
# Fixtures among them: pytest finds those by name in this module.
from test_groups_api import (  # noqa: E402,F401
    PG, _account, _days_ago, _block, _break_key, _close, _delete, _drop_photo,
    _events, _files_of, _friend, _headers, _idle_maintenance, _in_group,
    _jobs_for, _join, _keys, _leave, _lines, _list, _made_by, _match,
    _overtaken_by, _page, _person, _pg_factory, _photo_of, _rename, _restrict,
    _reword, _say, _send_invites, _sent, _set_member, _set_photo, _set_role,
    _talk, _together, _told, client, db, pg_only, storage)
from test_groups_notify import _bells, _of, told  # noqa: E402,F401

RECEIVED = (200, {"status": "received"})
NO_GROUP = (404, {"detail": "Group not found"})
NO_MESSAGE = (404, {"detail": "Message not found"})
NOT_YOURSELF = (400, {"detail": "Cannot report yourself"})
WORDS = "meet me alone or else"
UNOPENED = "This message could not be opened."
# How each thing a moderator does to a group is audited.
MODERATED = ("group_name_reset", "group_photo_reset", "group_close")


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _clean_reports(db):
    """What a report leaves behind and test_groups_api.py's own cleaning does
    not know of. Runs before that one, which takes the reports away."""
    main._report_hits.clear()
    yield
    main._report_hits.clear()
    db.rollback()
    mine = [i for (i,) in db.query(main.SafetyReport.id).filter(
        main.SafetyReport.reporter_email.like("%@groups.test"))]
    db.query(main.SafetyEvidence).filter(
        main.SafetyEvidence.report_id.in_(mine)).delete()
    db.query(main.ConnectReport).filter(
        main.ConnectReport.reporter_email.like("%@groups.test")).delete()
    db.query(main.AuditLog).filter(main.AuditLog.action.in_((
        "group_message_report", "group_report", "message_report",
        "evidence_view", *MODERATED))).delete()
    db.query(main.User).filter_by(email="admin@reports.test").delete()
    db.commit()


# ── Reporting, and what the queue then holds ─────────────────────────────────

def _report(person, group, message_id, reason="Harassment", **body):
    return _in_group(person, "POST", group, f"messages/{message_id}/report",
                     reason=reason, **body)


def _report_group(person, group, about="name", reason="Harassment", **body):
    """With what the phone shows, which is what is stored unless `body` says
    `shown`."""
    with main.SessionLocal() as db:
        row = db.query(main.ConnectGroup).filter_by(
            ref=getattr(group, "ref", group)).first()
        body.setdefault("shown", (row and (
            row.photo_url if about == "photo" else row.name)) or "nothing")
    return _in_group(person, "POST", group, "report", about=about,
                     reason=reason, **body)


def _reports(db, person):
    """This person's reports, oldest first."""
    db.rollback()
    return (db.query(main.SafetyReport)
              .filter_by(reporter_email=person.email)
              .order_by(main.SafetyReport.id).populate_existing().all())


def _evidence(db, report):
    """[(kind, the words, sent_at)] of a report, as an admin would open it."""
    rows = (db.query(main.SafetyEvidence).filter_by(report_id=report.id)
              .order_by(main.SafetyEvidence.id).all())
    assert len(rows) == report.evidence_count
    for row in rows:
        assert not row.sig_valid and not row.recipient_bound
    return [(row.kind, main.key_service.unwrap_evidence(
        report.id, row.wrapped).decode(), row.sent_at) for row in rows]


def _only(db, person):
    (report,) = _reports(db, person)
    return report


def _ask_admin(method, path, **kw):
    """An admin's request for the Safety queue."""
    email = "admin@reports.test"
    with main.SessionLocal() as session:
        if not session.query(main.User).filter_by(email=email).first():
            session.add(main.User(user_name="reports_admin", email=email,
                                  password="x", role="Admin", status="Active",
                                  joined="2026-01-01"))
            session.commit()
    token = main.create_session_token(email, amr="otp")
    return client.request(method, f"/api/admin/safety/{path}", headers={
        "authorization": f"Bearer {token}",
        "content-type": "application/json"}, **kw)


def _admin(method, path, **kw):
    """The answer to one that has to succeed."""
    answer = _ask_admin(method, path, **kw)
    assert answer.status_code == 200, answer.text
    return answer.json()


def _audits(db, *actions):
    db.rollback()
    return [(a.actor, a.action, a.target, a.detail, a.severity)
            for a in db.query(main.AuditLog)
            .filter(main.AuditLog.action.in_(actions))
            .order_by(main.AuditLog.id)]


# ── A message ────────────────────────────────────────────────────────────────

def test_message_report_quotes_what_the_server_has_stored(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(ben, group, WORDS))
    answer = _report(asha, group, said["id"], note="he said he would kill me",
                     message_text="something worse", text="something worse",
                     quote="something worse", evidence=["something worse"],
                     reported_email="someone@else.test", sent_at="2020-01-01")
    assert _told(answer) == RECEIVED
    report = _only(db, asha)
    assert (report.source, report.context, report.group_id, report.status) == (
        "connect", "group_message", group.id, "Open")
    assert (report.reported_email, report.reported_key) == (ben.email, None)
    assert (report.reason, report.note) == (
        "harassment", "he said he would kill me")
    assert not report.evidence_verified
    assert _evidence(db, report) == [
        ("group_message", WORDS, said["created_at"])]


def test_message_report_leaves_the_words_only_in_the_evidence(db, caplog):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(ben, group, WORDS))
    with caplog.at_level(logging.DEBUG):
        # Even when the reporter writes them out where a reason belongs.
        answer = _report(asha, group, said["id"], reason=f"Spam: {WORDS}",
                         note="n")
    assert _told(answer) == RECEIVED
    assert WORDS not in caplog.text
    report = _only(db, asha)
    (row,) = db.query(main.SafetyEvidence).filter_by(report_id=report.id)
    for column in main.SafetyReport.__table__.columns:
        assert WORDS not in str(getattr(report, column.name))
    assert WORDS not in row.wrapped
    assert _audits(db, "group_message_report") == [
        ("system", "group_message_report", ben.email, "spam", "warning")]
    db.rollback()
    for entry in db.query(main.AuditLog):
        assert WORDS not in f"{entry.target} {entry.detail}"


@pytest.mark.parametrize("sent, word, note", [
    ({"reason": "Inappropriate content"}, "other", "Inappropriate content"),
    ({"reason": "Spam or scam", "note": "  "}, "spam", "Spam or scam"),
    ({"reason": "Threats", "note": "x" * 600}, "threats", "x" * 500),
    ({"reason": "", "note": None}, "other", None),
    ({"reason": "Spam", "note": "a\x00<script>b</script>c \ud83d"}, "spam",
     "abc ?"),
])
def test_message_report_keeps_the_reason_and_a_clean_note(db, sent, word, note):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(ben, group))
    assert _told(_report(asha, group, said["id"], **sent)) == RECEIVED
    report = _only(db, asha)
    assert (report.reason, report.note) == (word, note)


def test_message_report_shows_in_the_admin_queue(db):
    """The panel does not know these kinds yet, and the server shows them the
    way it shows an older app's quote: as text that nobody signed."""
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(ben, group, WORDS))
    assert _told(_report(asha, group, said["id"])) == RECEIVED
    report_id = _only(db, asha).id
    (listed,) = [r for r in _admin("GET", "reports?source=connect")["items"]
                 if r["id"] == report_id]
    assert listed["reported_email"] == ben.email
    assert asha.email not in json.dumps(listed)
    case = _admin("GET", f"reports/{report_id}")
    assert WORDS not in json.dumps(case)
    assert case["report"]["context"] == "group_message"
    (item,) = case["evidence"]
    assert (item["kind"], item["sent_at"]) == (
        "group_message", said["created_at"])
    assert not item["sig_valid"] and not item["recipient_bound"]
    (shown,) = _admin("POST", f"evidence/{report_id}/view", json={
        "reason": "checking a report"})["items"]
    assert (shown["text"], shown["readable"], shown["sig_recheck"]) == (
        WORDS, True, False)


@pytest.mark.parametrize("change", [
    lambda ben, group, m: _reword(ben, group, m, "have a lovely day"),
    lambda ben, group, m: _delete(ben, group, m),
])
def test_message_report_outlives_a_change_to_the_message(db, change):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(ben, group, WORDS))
    assert _told(_report(asha, group, said["id"])) == RECEIVED
    assert change(ben, group, said["id"]).status_code == 200
    assert _evidence(db, _only(db, asha)) == [
        ("group_message", WORDS, said["created_at"])]


def test_message_report_says_that_the_words_were_changed_and_when(db):
    """Or a threat turned into something harmless would make the reporter look
    like a liar."""
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(ben, group, "I will find you"))
    db.query(main.ConnectGroupMessage).filter_by(id=said["id"]).update(
        {"created_at": _days_ago(0, 120)})
    db.commit()
    assert _reword(ben, group, said["id"], WORDS).status_code == 200
    (row,) = db.query(main.ConnectGroupMessage).filter_by(id=said["id"])
    assert row.edited_at and row.edited_at != row.created_at
    assert _told(_report(asha, group, said["id"])) == RECEIVED
    assert _evidence(db, _only(db, asha)) == [
        ("group_message_edited", WORDS, row.edited_at)]


def test_message_report_from_outside_is_not_found(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben)
    said = _sent(_talk(ben, group))
    assert _send_invites(asha, group, [cy]).status_code == 200
    outside = [cy, _person(db, "Stranger")]
    for status in ("declined", "cancelled", "left", "removed"):
        person = _person(db)
        _join(db, group, person, status=status, role="admin")
        _set_member(db, group, person, first_message_id=1)
        outside.append(person)
    for person in outside:
        assert _told(_report(person, group, said["id"])) == NO_GROUP
        assert _told(_report(person, "made-up", said["id"])) == NO_GROUP
        assert _reports(db, person) == []


def test_message_report_needs_a_message_they_can_see(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group, other = _made_by(db, asha, ben), _made_by(db, asha, ben)
    before = _sent(_talk(ben, group))["id"]
    elsewhere = _sent(_talk(ben, other))["id"]
    assert _send_invites(asha, group, [cy]).status_code == 200
    assert _in_group(cy, "POST", group, "accept").status_code == 200
    gone = _sent(_talk(ben, group))["id"]
    assert _delete(ben, group, gone).status_code == 200
    line = _lines(db, group)[-1][0]
    for number in (before, elsewhere, gone, line, 0, -1, 2 ** 31, 2 ** 70):
        assert _told(_report(cy, group, number)) == NO_MESSAGE
    assert _reports(db, cy) == []
    # And the ones who were there may report what was said then.
    assert _told(_report(asha, group, before)) == RECEIVED


def test_message_report_is_not_for_ones_own(db):
    asha = _person(db)
    group = _made_by(db, asha)
    said = _sent(_talk(asha, group))
    assert _told(_report(asha, group, said["id"])) == NOT_YOURSELF
    assert _reports(db, asha) == []


def test_message_report_after_blocking_its_author(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(ben, group, WORDS))
    _block(db, asha, ben)
    assert _page(asha, group)["messages"][-1]["hidden"]
    assert _told(_report(asha, group, said["id"])) == RECEIVED
    assert _evidence(db, _only(db, asha))[0][1] == WORDS


def test_reports_are_open_to_somebody_restricted(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(asha, group))
    _restrict(db, ben)
    assert _told(_report(ben, group, said["id"])) == RECEIVED
    assert _told(_report_group(ben, group)) == RECEIVED


def test_message_whose_author_was_erased_is_reported_about_nobody(db):
    """Nor may one such report take in another: it could be about somebody
    else, and nothing would say so."""
    asha = _person(db)
    group = _made_by(db, asha)
    one, two = (_say(db, group, None, words) for words in ("one", "two"))
    for number in (one, two, one):
        assert _told(_report(asha, group, number)) == RECEIVED
    first, second = _reports(db, asha)
    for report, words in ((first, "one"), (second, "two")):
        assert (report.reported_email, report.group_id) == (None, group.id)
        assert [e[1] for e in _evidence(db, report)] == [words]


# ── A message that will not open ─────────────────────────────────────────────

@pytest.mark.parametrize("fault", ["broken", "missing"])
def test_message_with_a_key_at_fault_is_reported_and_so_is_the_key(
        db, monkeypatch, fault):
    noted = []
    monkeypatch.setattr(main, "_audit", lambda *a, **k: noted.append((a, k)))
    main._AUDIT_SEEN.clear()
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(ben, group, WORDS))
    if fault == "broken":
        _break_key(db, group, 1)
    else:
        db.query(main.ConnectGroupKey).filter_by(group_id=group.id).delete()
        db.commit()
    assert _told(_report(asha, group, said["id"])) == RECEIVED
    report = _only(db, asha)
    assert report.reported_email == ben.email
    assert _evidence(db, report) == [
        ("group_message_unopened", UNOPENED, said["created_at"])]
    assert [(a[1], k["detail"]) for a, k in noted] == [
        ("group_message_report", "harassment"),
        ("group_key_unwrap_failed", f"group {group.id} version 1")]


def test_message_that_will_not_open_with_a_good_key_is_reported(
        db, monkeypatch):
    noted = []
    monkeypatch.setattr(main, "_audit", lambda *a, **k: noted.append(a[1]))
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    _keys(asha, group)                   # which makes the key
    # Said a second apart, so they are two things and not one twice.
    for at in ("2026-12-01 10:00:00", "2026-12-01 10:00:01"):
        said = _say(db, group, ben, "junk", encrypted=True, key_version=1,
                    created_at=at)
        assert _told(_report(asha, group, said)) == RECEIVED
    assert _evidence(db, _only(db, asha)) == [
        ("group_message_unopened", UNOPENED, "2026-12-01 10:00:00"),
        ("group_message_unopened", UNOPENED, "2026-12-01 10:00:01")]
    assert noted == ["group_message_report"] * 2


# ── The group's name and photo ───────────────────────────────────────────────

def test_group_name_is_reported_about_whoever_set_it(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    assert _set_role(asha, group, ben, "admin").status_code == 200
    assert _rename(ben, group, "Bad taste").status_code == 200
    assert _told(_report_group(cy, group, name="Worse taste",
                               note="look")) == RECEIVED
    assert _audits(db, "group_report") == [
        ("system", "group_report", ben.email, "harassment", "warning")]
    # A new name from somebody else changes nothing about that report.
    assert _rename(asha, group, "Skye again").status_code == 200
    report = _only(db, cy)
    assert (report.source, report.context, report.group_id, report.note) == (
        "connect", "group_name", group.id, "look")
    assert report.reported_email == ben.email
    assert _evidence(db, report) == [("group_name", "Bad taste", None)]
    # And one about the new name is about whoever set that.
    assert _told(_report_group(cy, group)) == RECEIVED
    assert [r.reported_email for r in _reports(db, cy)] == [
        ben.email, asha.email]


@pytest.mark.parametrize("about", ["name", "photo"])
def test_group_report_is_only_about_what_the_reporter_was_looking_at(
        db, storage, about):
    """Asha puts right what Ben did while Cy still sees it. Cy's report must not
    be about her."""
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    assert _set_role(asha, group, ben, "admin").status_code == 200
    if about == "name":
        assert _rename(ben, group, "Bad taste").status_code == 200
        old = "Bad taste"
        assert _rename(asha, group, "Skye again").status_code == 200
    else:
        old = _set_photo(ben, group).json()["photo_url"]
        assert _set_photo(asha, group).status_code == 200
    assert _told(_report_group(cy, group, about, shown=old)) == (
        409, {"detail": "This was changed just now. Please look again."})
    assert _reports(db, cy) == []
    assert _in_group(cy, "POST", group, "report", about=about,
                     reason="Spam").status_code == 422
    assert _told(_report_group(cy, group, about)) == RECEIVED
    assert _only(db, cy).reported_email == asha.email


def test_group_photo_is_reported_about_whoever_set_it(db, storage):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    none = _told(_report_group(cy, group, "photo"))
    assert none == (404, {"detail": "Photo not found"})
    assert _set_role(asha, group, ben, "admin").status_code == 200
    photo = _set_photo(ben, group).json()["photo_url"]
    assert _told(_report_group(cy, group, "photo")) == RECEIVED
    assert _told(_report_group(ben, group, "photo")) == NOT_YOURSELF
    assert _drop_photo(asha, group).status_code == 200
    report = _only(db, cy)
    assert (report.context, report.reported_email) == ("group_photo", ben.email)
    assert _evidence(db, report) == [("group_photo", photo, None)]


def test_group_report_is_open_to_somebody_invited_but_a_message_is_not(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha)
    said = _sent(_talk(asha, group))
    assert _send_invites(asha, group, [ben]).status_code == 200
    assert _told(_report(ben, group, said["id"])) == NO_GROUP
    assert _told(_report_group(ben, group)) == RECEIVED
    assert _only(db, ben).reported_email == asha.email


def test_group_report_from_outside_is_not_found(db):
    asha = _person(db)
    group = _made_by(db, asha)
    outside = [_person(db, "Stranger")]
    for status in ("declined", "cancelled", "left", "removed"):
        person = _person(db)
        _join(db, group, person, status=status, role="admin")
        outside.append(person)
    for person in outside:
        for about in ("name", "photo"):
            assert _told(_report_group(person, group, about)) == NO_GROUP
            assert _told(_report_group(person, "made-up", about)) == NO_GROUP
        assert _reports(db, person) == []


def test_group_report_is_not_for_a_name_one_set_and_only_for_two_things(db):
    asha = _person(db)
    group = _made_by(db, asha)
    assert _told(_report_group(asha, group)) == NOT_YOURSELF
    for about in ("members", "", None):
        assert _report_group(asha, group, about).status_code == 422
    assert _reports(db, asha) == []


def test_group_name_whose_setter_was_erased_is_reported_about_nobody(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group, other = _made_by(db, asha, ben), _made_by(db, asha, ben)
    db.query(main.ConnectGroup).filter(main.ConnectGroup.id.in_(
        (group.id, other.id))).update({"name_set_by_id": None})
    db.commit()
    for where in (group, other, group):
        assert _told(_report_group(ben, where)) == RECEIVED
    # The same name, but two groups.
    assert [(r.reported_email, r.group_id, r.evidence_count)
            for r in _reports(db, ben)] == [
        (None, group.id, 1), (None, other.id, 1)]


# ── One report or several ────────────────────────────────────────────────────

def test_the_same_message_reported_again_is_one_report_and_one_piece(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(ben, group, WORDS))
    for _ in range(3):
        assert _told(_report(asha, group, said["id"])) == RECEIVED
    assert len(_evidence(db, _only(db, asha))) == 1


def test_what_one_person_did_in_one_group_is_one_report(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, ben, asha)
    one, two = (_sent(_talk(ben, group, words)) for words in ("one", "two"))
    assert _told(_report(asha, group, one["id"])) == RECEIVED
    assert _told(_report(asha, group, two["id"])) == RECEIVED
    assert _told(_report_group(asha, group)) == RECEIVED
    report = _only(db, asha)
    assert [e[:2] for e in _evidence(db, report)] == [
        ("group_message", "one"), ("group_message", "two"),
        ("group_name", "Skye in May")]


def test_a_report_for_another_reason_is_another_report(db):
    """A threat after some spam must be where whoever looks for threats sees
    it. More for the same reason joins the first, and what it says is kept."""
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, ben, asha)
    one, two = (_sent(_talk(ben, group, words))["id"] for words in ("1", "2"))
    calls = [(one, "Spam", "Adverts"), (two, "Threats", "He says he knows me"),
             (two, "Spam", "Adverts again"), (one, "Threats", "This one too")]
    for message, reason, note in calls + calls:          # and retries of all
        main._report_hits.clear()
        assert _told(_report(asha, group, message, reason,
                             note=note)) == RECEIVED
    assert [(r.reason, r.note, [e[1] for e in _evidence(db, r)])
            for r in _reports(db, asha)] == [
        ("spam", "Adverts\nAdverts again", ["1", "2"]),
        ("threats", "He says he knows me\nThis one too", ["2", "1"])]


def test_a_report_whose_note_is_full_is_followed_by_another(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, ben, asha)
    said = _sent(_talk(ben, group, WORDS))["id"]
    notes = [str(n) * 500 for n in range(9)]
    for note in notes:
        main._report_hits.clear()
        assert _told(_report(asha, group, said, note=note)) == RECEIVED
    reports = _reports(db, asha)
    assert len(reports) == 2
    assert "\n".join(r.note for r in reports).split("\n") == notes
    assert [len(_evidence(db, r)) for r in reports] == [1, 1]


def test_a_group_and_a_one_to_one_chat_are_two_reports(db):
    asha, ben = _person(db), _person(db, "Ben")
    match_id = _match(db, asha, ben)
    group, other = _made_by(db, asha, ben), _made_by(db, asha, ben)

    def in_private():
        answer = client.post("/api/connect/report-message", json={
            "reporter_email": asha.email, "match_id": match_id,
            "reason": "Spam", "message_text": "buy this"},
            headers=_headers(asha))
        assert _told(answer) == RECEIVED

    in_private()
    for where in (group, other):
        said = _sent(_talk(ben, where, "buy this"))
        assert _told(_report(asha, where, said["id"])) == RECEIVED
    in_private()
    # Reported one to one, the same words twice are still two quotes.
    assert [(r.group_id, r.evidence_count) for r in _reports(db, asha)] == [
        (None, 2), (group.id, 1), (other.id, 1)]


def test_a_closed_report_takes_nothing_more(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(ben, group, WORDS))
    assert _told(_report(asha, group, said["id"])) == RECEIVED
    first = _only(db, asha)
    first.status = "Dismissed"
    db.commit()
    assert _told(_report(asha, group, said["id"])) == RECEIVED
    assert [r.evidence_count for r in _reports(db, asha)] == [1, 1]


# ── What bounds it ───────────────────────────────────────────────────────────

def test_reports_share_one_allowance_and_do_not_say_when_it_is_spent(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    for n in range(main._REPORT_LIMIT - 1):
        said = _sent(_talk(ben, group, f"number {n}"))
        assert _told(_report(asha, group, said["id"])) == RECEIVED
    # One more on the route for a person, and that was the last.
    answer = client.post("/api/connect/report", json={
        "reporter_email": asha.email, "reported_id": cy.handle,
        "reason": "Spam"}, headers=_headers(asha))
    assert _told(answer) == RECEIVED
    late = _sent(_talk(cy, group, "one too many"))
    assert _told(_report(asha, group, late["id"])) == RECEIVED
    counts = [(r.group_id, r.evidence_count) for r in _reports(db, asha)]
    assert counts == [(group.id, main._REPORT_LIMIT - 1), (None, 0)]
    assert len(_audits(db, "group_message_report")) == main._REPORT_LIMIT - 1


def test_a_report_that_is_full_is_followed_by_another(db, monkeypatch):
    monkeypatch.setattr(main, "EVIDENCE_PER_REPORT_CAP", 2)
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = [_sent(_talk(ben, group, words))["id"] for words in "abc"]
    for message in (*said, said[0], said[2]):            # and two retries
        assert _told(_report(asha, group, message)) == RECEIVED
    assert [[e[1] for e in _evidence(db, r)] for r in _reports(db, asha)] == [
        ["a", "b"], ["c"]]


def test_a_report_that_was_not_saved_says_nothing_of_it_in_the_log(
        db, monkeypatch, caplog):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, ben, asha)
    said = _sent(_talk(ben, group, WORDS))

    def broken(session, *args, **how):
        session.execute(main.text("SELECT :a, :b, :c FROM nowhere"), {
            "a": asha.email, "b": ben.email, "c": "my note"})

    monkeypatch.setattr(main, "_add_evidence", broken)
    phone = TestClient(main.app, raise_server_exceptions=False)
    answer = phone.post(
        f"/api/connect/groups/{group.ref}/messages/{said['id']}/report",
        json={"reason": "Spam", "note": "my note"}, headers=_headers(asha))
    assert _told(answer) == (500, {
        "detail": "Your report was not saved. Please try again."})
    assert "report not saved: OperationalError" in caplog.text
    for secret in (asha.email, ben.email, "my note"):
        assert secret not in caplog.text


def test_a_report_that_was_not_saved_is_not_answered_as_received(
        db, monkeypatch):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, ben, asha)
    said = _sent(_talk(ben, group, WORDS))
    phone = TestClient(main.app, raise_server_exceptions=False)

    def broken(*args, **how):
        raise RuntimeError("disk full")

    def ask(path, **body):
        return phone.post(f"/api/connect/groups/{group.ref}/{path}",
                          json={"reason": "Spam", **body},
                          headers=_headers(asha))

    with monkeypatch.context() as patched:
        patched.setattr(main.key_service, "wrap_evidence", broken)
        # More often than the allowance has room for: once that is spent every
        # answer is "received", so what failed must not have spent it.
        for _ in range(main._REPORT_LIMIT + 1):
            assert ask(f"messages/{said['id']}/report").status_code == 500
        assert ask("report", about="name",
                   shown="Skye in May").status_code == 500
    assert _reports(db, asha) == []
    assert _audits(db, "group_message_report", "group_report") == []
    assert _told(ask(f"messages/{said['id']}/report")) == RECEIVED
    assert _only(db, asha).evidence_count == 1


# ── Who learns of it ─────────────────────────────────────────────────────────

def test_nobody_in_the_group_can_tell(db, monkeypatch, storage):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    assert _set_role(asha, group, ben, "admin").status_code == 200
    assert _set_photo(ben, group).status_code == 200
    assert _rename(ben, group, "Bad taste").status_code == 200
    said = _sent(_talk(ben, group, WORDS))

    def seen():
        db.rollback()
        return ([(_page(p, group), _list(p), _in_group(
                    p, "GET", group, "").json()) for p in (asha, ben, cy)],
                [(b.user_email, b.type, b.payload, b.seen) for b in
                 db.query(main.ConnectNotification)
                 .order_by(main.ConnectNotification.id)],
                [(p.user_email, p.trust_score, p.shadowbanned) for p in
                 db.query(main.ConnectProfile)
                 .order_by(main.ConnectProfile.id)],
                db.query(main.ConnectReport).count())

    before, sent = seen(), []
    monkeypatch.setattr(main._connect_ws, "push",
                        lambda *a, **k: sent.append(a))
    monkeypatch.setattr(main, "_push_to_devices",
                        lambda *a, **k: sent.append(a))
    for person in (asha, cy):
        assert _told(_report(person, group, said["id"])) == RECEIVED
        assert _told(_report_group(person, group)) == RECEIVED
        assert _told(_report_group(person, group, "photo")) == RECEIVED
    assert seen() == before
    assert sent == []


def test_the_reporter_still_sees_their_own_list(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(ben, group, WORDS))
    assert _told(_report(asha, group, said["id"])) == RECEIVED
    answer = client.get("/api/nearby/reports/mine", headers=_headers(asha))
    assert answer.status_code == 200, answer.text
    (mine,) = answer.json()["reports"]
    assert (mine["source"], mine["status"]) == ("connect", "Received")
    assert ben.email not in answer.text and WORDS not in answer.text


def test_a_phone_cannot_file_these_as_a_nearby_report(db):
    asha = _person(db)
    for context in ("group_message", "group_name", "group_photo"):
        answer = client.post("/api/nearby/reports", json={
            "client_report_id": uuid.uuid4().hex, "reason": "spam",
            "context": context, "reported_key": "00" * 32},
            headers=_headers(asha))
        assert answer.status_code == 422
    assert _reports(db, asha) == []


# ── What a moderator can do to the group ─────────────────────────────────────

WHY = "The name insults other travellers."
GONE = (404, {"detail": "This group no longer exists."})
CLOSED = (409, {"detail": "This group is already closed."})
NOT_ABOUT_IT = (422, {"detail": "That report isn't about this group."})
ACTIONS = ("reset-name", "reset-photo", "close")


def _moderate(group, action, report, reason=WHY, **body):
    return _ask_admin(
        "POST", f"groups/{getattr(group, 'id', group)}/{action}",
        # Written out, as in _in_group: half a pair would not be sent else.
        content=json.dumps({"report_id": report, "reason": reason, **body}))


def _case(db, *, photo=True):
    """Asha's group with Ben in charge of it as well, Cy who reported its name,
    and Dee who is invited. The name and the photo are Ben's."""
    asha = _person(db)
    ben, cy, dee = (_friend(db, asha, n) for n in ("Ben", "Cy", "Dee"))
    group = _made_by(db, asha, ben, cy)
    assert _set_role(asha, group, ben, "admin").status_code == 200
    assert _rename(ben, group, "Bad taste").status_code == 200
    url = _set_photo(ben, group).json()["photo_url"] if photo else None
    assert _send_invites(asha, group, [dee]).status_code == 200
    assert _told(_report_group(cy, group, note="look")) == RECEIVED
    return SimpleNamespace(asha=asha, ben=ben, cy=cy, dee=dee, group=group,
                           photo=url, report=_only(db, cy).id)


def _row(db, group):
    db.rollback()
    row = (db.query(main.ConnectGroup).filter_by(id=group.id)
             .populate_existing().one())
    return {c.name: getattr(row, c.name) for c in row.__table__.columns}


def _nothing_happened(db, c, call):
    """The answer to `call`, which must leave no trace anywhere."""
    def all_of_it():
        return (_row(db, c.group), _lines(db, c.group),
                _audits(db, *MODERATED), c.photo and _jobs_for(db, c.photo))
    before = all_of_it()
    answer = call()
    assert all_of_it() == before
    return _told(answer)


def test_moderator_resets_the_name(db, storage, told):
    c = _case(db)
    told.clear()
    answer = _moderate(c.group, "reset-name", c.report, reason=f"  {WHY}\x00 ")
    assert _told(answer) == (200, {"changed": True, "group": {
        "name": "Group", "photo_url": c.photo, "people": 3,
        "closed": False, "erased": False}})
    row = _row(db, c.group)
    # Nobody chose it, so nobody answers for it.
    assert (row["name"], row["name_set_by_id"]) == ("Group", None)
    assert (row["photo_url"], row["photo_set_by_id"]) == (c.photo, c.ben.id)
    assert _events(db, c.group)[-1] == ("goyo_renamed", None)
    assert told.heard("group_changed") == _of(c.asha, c.ben, c.cy)
    assert told.pushes == []
    assert _audits(db, *MODERATED) == [
        ("admin@reports.test", "group_name_reset", f"group:{c.group.id}",
         f"report:{c.report} {WHY}", "warning")]
    assert _list(c.asha)["groups"][0]["name"] == "Group"
    # An admin of the group may name it again.
    assert _rename(c.asha, c.group, "Skye").status_code == 200


def test_moderator_resets_the_name_on_the_chats_people_kept(db, storage):
    c = _case(db)
    assert _leave(c.cy, c.group).status_code == 200
    (kept,) = _list(c.cy)["kept"]
    assert kept["name"] == "Bad taste"
    assert _moderate(c.group, "reset-name", c.report).status_code == 200
    (kept,) = _list(c.cy)["kept"]
    assert kept["name"] == _page(c.cy, c.group)["kept"]["name"] == "Group"


def test_the_name_a_group_is_reset_to_is_one_anybody_may_give(db):
    assert main._group_name(main.GROUP_RESET_NAME) == main.GROUP_RESET_NAME


def test_moderator_takes_the_photo_off_and_the_file_goes(db, storage, told):
    c = _case(db)
    told.clear()
    assert _files_of(c.photo) <= set(storage.files)
    answer = _moderate(c.group, "reset-photo", c.report)
    assert _told(answer) == (200, {"changed": True, "group": {
        "name": "Bad taste", "photo_url": None, "people": 3,
        "closed": False, "erased": False}})
    assert _photo_of(db, c.group) == (None, None)
    assert not _files_of(c.photo) & set(storage.files)
    assert len(_jobs_for(db, c.photo)) == 1
    assert _events(db, c.group)[-1] == ("goyo_photo_removed", None)
    assert told.heard("group_changed") == _of(c.asha, c.ben, c.cy)
    assert [a[1:4] for a in _audits(db, *MODERATED)] == [
        ("group_photo_reset", f"group:{c.group.id}", f"report:{c.report} {WHY}")]


def test_moderator_closes_the_group_as_its_own_admin_would(db, storage, told):
    c = _case(db)
    assert _bells(db, c.dee)
    told.clear()
    answer = _moderate(c.group, "close", c.report)
    assert _told(answer) == (200, {"changed": True, "group": {
        "name": "Bad taste", "photo_url": c.photo, "people": 3,
        "closed": True, "erased": False}})
    # Whoever was invited hears of it too, and their bell row goes.
    assert told.heard("group_changed") == _of(c.asha, c.ben, c.cy, c.dee)
    assert _bells(db, c.dee) == []
    for person in (c.asha, c.ben, c.cy, c.dee):
        assert _list(person) == {"groups": [], "invitations": [], "kept": []}
        assert _told(_in_group(person, "GET", c.group, "")) == NO_GROUP
    assert _events(db, c.group)[-1] == ("goyo_closed", None)
    assert [a[1:4] for a in _audits(db, *MODERATED)] == [
        ("group_close", f"group:{c.group.id}", f"report:{c.report} {WHY}")]
    # Kept for 30 days, then erased with its photo.
    assert main.erase_closed_groups(db) == 0
    assert _files_of(c.photo) <= set(storage.files)
    db.query(main.ConnectGroup).filter_by(id=c.group.id).update(
        {"closed_at": _days_ago(31)})
    db.commit()
    assert main.erase_closed_groups(db) == 1
    assert len(_jobs_for(db, c.photo)) == 1


def test_the_group_reads_that_goyo_did_it_and_no_more(db, storage, told):
    """Neither who decided it, nor who asked for it, nor why."""
    c = _case(db)
    told.clear()
    assert _moderate(c.group, "reset-name", c.report).status_code == 200
    assert _moderate(c.group, "reset-photo", c.report).status_code == 200
    for person in (c.asha, c.ben, c.cy):
        page = _page(person, c.group)
        assert [(m["kind"], m["text"], m["sender"], m["subject"], m["mine"])
                for m in page["messages"][-2:]] == [
            ("system", "goyo_renamed", None, None, False),
            ("system", "goyo_photo_removed", None, None, False)]
        (listed,) = _list(person)["groups"]
        seen = json.dumps([page, listed, told.live], default=str)
        for secret in (WHY, "admin@reports.test", "reports_admin", "report"):
            assert secret not in seen
    assert not any(line[2] for line in _lines(db, c.group)[-2:])


@pytest.mark.parametrize("action", ACTIONS)
def test_moderator_doing_it_again_changes_nothing(db, storage, told, action):
    c = _case(db)
    first = _moderate(c.group, action, c.report).json()
    assert first["changed"]
    told.clear()
    again = _nothing_happened(
        db, c, lambda: _moderate(c.group, action, c.report))
    assert again == (200, {"changed": False, "group": first["group"]})
    assert told.live == []


@pytest.mark.parametrize("action", ACTIONS)
def test_moderator_needs_a_report_about_that_very_group(db, storage, action):
    c = _case(db)
    other = _made_by(db, c.ben, c.asha)
    assert _told(_report_group(c.asha, other)) == RECEIVED
    about_other = _only(db, c.asha).id
    client.post("/api/connect/report", json={
        "reporter_email": c.dee.email, "reported_id": c.asha.handle,
        "reason": "Spam"}, headers=_headers(c.dee))
    about_nobodys_group = _only(db, c.dee).id
    for report in (about_other, about_nobodys_group, 2 ** 31 - 1):
        assert _nothing_happened(db, c, lambda: _moderate(
            c.group, action, report)) == NOT_ABOUT_IT
    # Nor does this report open another group, or a number that is none.
    for group in (other, 0, -1, 2 ** 70):
        assert _nothing_happened(db, c, lambda: _moderate(
            group, action, c.report)) == NOT_ABOUT_IT
    for report in (0, -1, 2 ** 70, None, "x"):
        assert _nothing_happened(db, c, lambda: _moderate(
            c.group, action, report))[0] == 422


@pytest.mark.parametrize("action", ACTIONS)
def test_moderator_has_to_say_why(db, storage, action):
    c = _case(db)
    for reason in ("", "too short", " " * 40, "\x00" * 40, "x" * 1001, None,
                   "\u200b" * 40, "\u3164" * 40, "\u200f" * 40, "\ud83d" * 40,
                   "short" + "\u200b" * 40):
        assert _nothing_happened(db, c, lambda: _moderate(
            c.group, action, c.report, reason))[0] == 422
    assert _nothing_happened(db, c, lambda: _ask_admin(
        "POST", f"groups/{c.group.id}/{action}",
        json={"report_id": c.report}))[0] == 422


def test_a_reason_that_could_not_be_stored_is_still_audited(db, storage):
    """Half a surrogate pair would make the audit row fail, and that fails in
    silence."""
    c = _case(db)
    answer = _moderate(c.group, "close", c.report, WHY + "\ud83d")
    assert answer.status_code == 200, answer.text
    assert [a[3] for a in _audits(db, *MODERATED)] == [
        f"report:{c.report} {WHY}"]


@pytest.mark.parametrize("fails", [main.AuditLog, main.ConnectGroupMessage])
@pytest.mark.parametrize("action", ACTIONS)
def test_nothing_is_done_that_the_audit_log_or_the_chat_does_not_say(
        db, storage, told, action, fails):
    """The audit row is the only record of who did it, and pressing the button
    again would find nothing left to do."""
    c = _case(db)
    told.clear()

    def refuse(mapper, connection, target):
        raise RuntimeError("the database is full")

    before = _row(db, c.group), _lines(db, c.group)
    event.listen(fails, "before_insert", refuse)
    try:
        with pytest.raises(RuntimeError):
            _moderate(c.group, action, c.report)
    finally:
        event.remove(fails, "before_insert", refuse)
    assert (_row(db, c.group), _lines(db, c.group)) == before
    assert _audits(db, *MODERATED) == [] and told.live == []
    assert _jobs_for(db, c.photo) == []
    assert _files_of(c.photo) <= set(storage.files)
    assert _moderate(c.group, action, c.report).json()["changed"] is True


@pytest.mark.parametrize("action", ACTIONS)
def test_phones_and_storage_hear_of_it_once_it_is_saved(
        db, storage, monkeypatch, action):
    """A phone looks at the group again at once. And the storage can be slow,
    while everybody waits for the lock."""
    c, seen = _case(db), []
    event_of, job_of = main._group_event, main._run_media_job_now

    def heard(*args, **kwargs):
        row = _row(db, c.group)
        seen.append((row["name"], row["photo_url"], row["closed_at"] is None))
        return event_of(*args, **kwargs)

    def deleted(job_id):
        assert not main._PAIR_LOCK.locked()
        return job_of(job_id)

    monkeypatch.setattr(main, "_group_event", heard)
    monkeypatch.setattr(main, "_run_media_job_now", deleted)
    assert _moderate(c.group, action, c.report).status_code == 200
    assert seen == [{"reset-name": ("Group", c.photo, True),
                     "reset-photo": ("Bad taste", None, True),
                     "close": ("Bad taste", c.photo, False)}[action]]


def test_what_was_put_right_meanwhile_is_left_alone(db, storage):
    """The panel says what the moderator was looking at."""
    c = _case(db)
    assert _rename(c.asha, c.group, "Skye trip").status_code == 200
    better = _set_photo(c.asha, c.group).json()["photo_url"]
    changed = (409, {"detail": "This was changed just now. Please look again."})
    assert _nothing_happened(db, c, lambda: _moderate(
        c.group, "reset-name", c.report, shown="Bad taste")) == changed
    assert _nothing_happened(db, c, lambda: _moderate(
        c.group, "reset-photo", c.report, shown=c.photo)) == changed
    assert _files_of(better) <= set(storage.files)
    for action, shown in (("reset-name", "Skye trip"), ("reset-photo", better)):
        assert _moderate(c.group, action, c.report,
                         shown=shown).json()["changed"] is True
        # Another moderator was first: that is no reason to refuse.
        again = _moderate(c.group, action, c.report, shown=shown)
        assert (again.status_code, again.json()["changed"]) == (200, False)


def test_moderator_finds_a_group_that_is_closed_already(db, storage):
    c = _case(db)
    assert _close(c.asha, c.group).status_code == 200
    for action in ("reset-name", "reset-photo"):
        assert _nothing_happened(db, c, lambda: _moderate(
            c.group, action, c.report)) == CLOSED
    code, answer = _nothing_happened(db, c, lambda: _moderate(
        c.group, "close", c.report))
    assert (code, answer["changed"], answer["group"]["closed"]) == (
        200, False, True)


def test_moderator_finds_a_group_that_was_erased(db, storage):
    """Everybody left. The report is still there, and says so."""
    c = _case(db)
    for person in (c.ben, c.cy, c.asha):
        assert _leave(person, c.group).status_code == 200
    db.query(main.ConnectGroup).filter_by(id=c.group.id).update(
        {"emptied_at": "2026-01-01 00:00:00"})
    db.commit()
    assert main.erase_closed_groups(db) == 1
    for action in ACTIONS:
        assert _told(_moderate(c.group, action, c.report)) == GONE
    assert _audits(db, *MODERATED) == []
    case = _admin("GET", f"reports/{c.report}")
    assert case["report"]["group_id"] == c.group.id
    assert case["group"] == {"name": None, "photo_url": None, "people": None,
                             "closed": None, "erased": True}


def test_report_detail_shows_the_group_as_it_is_now(db, storage):
    c = _case(db)
    _account(db, c.cy, "Deleted")            # not counted, as in the app
    case = _admin("GET", f"reports/{c.report}")
    assert case["report"]["group_id"] == c.group.id
    assert case["group"] == {"name": "Bad taste", "photo_url": c.photo,
                             "people": 2, "closed": False, "erased": False}
    shown = json.dumps(case["group"])
    for person in (c.asha, c.ben, c.cy, c.dee):
        assert person.email not in shown and person.name not in shown
    assert _close(c.asha, c.group).status_code == 200
    assert _admin("GET", f"reports/{c.report}")["group"]["closed"] is True


def test_report_that_is_not_about_a_group_has_none(db):
    asha = _person(db)
    ben = _friend(db, asha)
    answer = client.post("/api/connect/report", json={
        "reporter_email": asha.email, "reported_id": ben.handle,
        "reason": "Spam"}, headers=_headers(asha))
    assert _told(answer) == RECEIVED
    report = _only(db, asha).id
    case = _admin("GET", f"reports/{report}")
    assert case["group"] is None and case["report"]["group_id"] is None
    (listed,) = [r for r in _admin("GET", "reports?source=connect")["items"]
                 if r["id"] == report]
    assert listed["group_id"] is None


@pg_only
def test_moderator_waits_for_the_group_and_then_judges_afresh(
        PG, monkeypatch, storage):
    """What was true when the moderator pressed the button may not be by the
    time the group is free."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        def closes(session):
            main._lock_group(session, c.group.id).closed_at = main._now_str()

        def erases(session):
            main._erase_group(session, main._lock_group(session, c.group.id))

        for change, answer in ((closes, CLOSED), (erases, GONE)):
            main._report_hits.clear()
            c, done = _case(db), len(_audits(db, *MODERATED))
            assert _told(_overtaken_by(PG, change, lambda: _moderate(
                c.group, "reset-name", c.report))) == answer
            assert len(_audits(db, *MODERATED)) == done
            assert ("goyo_renamed", None) not in _events(db, c.group)


@pg_only
@pytest.mark.parametrize("action", ACTIONS)
def test_two_moderators_at_once_do_it_once(PG, monkeypatch, storage, action):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        c = _case(db)
        lines = len(_lines(db, c.group))
        done = len(_audits(db, *MODERATED))
        answers = _together(monkeypatch, *[
            lambda: _moderate(c.group, action, c.report)] * 2,
            at="_lock_group")
        assert [a.status_code for a in answers] == [200, 200]
        assert sorted(a.json()["changed"] for a in answers) == [False, True]
        assert len(_lines(db, c.group)) == lines + 1
        assert len(_audits(db, *MODERATED)) == done + 1
        assert len(_jobs_for(db, c.photo)) == (action == "reset-photo")


@pg_only
def test_moderating_is_the_same_on_postgres(PG, monkeypatch, storage, told):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        def fresh():
            """The checks read every audit row there is."""
            main._report_hits.clear()
            db.query(main.AuditLog).delete()
            db.commit()

        for test in (test_moderator_resets_the_name,
                     test_moderator_takes_the_photo_off_and_the_file_goes,
                     test_moderator_closes_the_group_as_its_own_admin_would):
            fresh()
            test(db, storage, told)
        for test in (test_a_reason_that_could_not_be_stored_is_still_audited,
                     test_moderator_finds_a_group_that_was_erased,
                     test_report_detail_shows_the_group_as_it_is_now):
            fresh()
            test(db, storage)
        fresh()
        test_moderator_needs_a_report_about_that_very_group(
            db, storage, "close")


@pg_only
def test_reports_work_the_same_on_postgres(PG, monkeypatch, storage):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        for test in (test_message_report_quotes_what_the_server_has_stored,
                     test_message_report_needs_a_message_they_can_see,
                     test_message_whose_author_was_erased_is_reported_about_nobody,
                     test_group_name_whose_setter_was_erased_is_reported_about_nobody,
                     test_the_same_message_reported_again_is_one_report_and_one_piece,
                     test_a_group_and_a_one_to_one_chat_are_two_reports):
            main._report_hits.clear()
            test(db)
        test_group_photo_is_reported_about_whoever_set_it(db, storage)
        main._report_hits.clear()
        test_message_report_keeps_the_reason_and_a_clean_note(
            db, {"reason": "Spam", "note": "a\x00b \ud83d"}, "spam", "ab ?")
