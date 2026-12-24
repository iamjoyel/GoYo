"""What becomes of somebody's groups when their account is deleted, suspended,
restored or erased.

What it has to hold: a group is never left with nobody to run it, whatever
happens in between; the deletion itself never fails because of a group; coming
back within the 30 days brings the membership back; and once an account is
erased no group table names it or holds a word or a photo of theirs, while what
other people said stays as it was.

The people, groups and requests are made with the helpers of test_groups_api.py.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import json
import logging
import os
import sys
import threading
import uuid
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_groups_deletion.db")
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
from sqlalchemy import event, func, text  # noqa: E402
# Fixtures among them: pytest finds those by name in this module.
from test_groups_api import (  # noqa: E402,F401
    PG, _admins, _answer, _close, _details, _events, _files_of, _friend, _headers,
    _idle_maintenance, _joined, _keys, _leave, _like, _list, _listed,
    _made_by, _match, _message, _opened, _page, _person, _pg_factory,
    _photo_of, _queries, _remove, _rename, _seal, _send, _send_invites, _sent,
    _set_member, _set_photo, _set_role, _stored, _talk, _until_blocking,
    _version, client, db, pg_only, storage)
from test_groups_notify import _bells, _of, told  # noqa: E402,F401
from test_groups_reports import _evidence, _report, _report_group  # noqa: E402

PASSWORD = "right-password-1"
KEY_CHANGED = (409, {"detail": {"code": "key_changed"}})


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _clean(session):
    """What deleting an account leaves behind, and groups that no longer say
    who made them: test_groups_api.py's own cleaning finds neither."""
    session.rollback()
    here = "%@groups.test"
    for column in (main.DeletedAccount.email, main.DeletionRequest.email,
                   main.UserCoin.user_email, main.LoginEvent.user_email,
                   main.AuditLog.target, main.AuditLog.actor):
        session.query(column.class_).filter(
            func.lower(column).like(here)).delete(synchronize_session=False)
    reports = [i for (i,) in session.query(main.SafetyReport.id).filter(
        main.SafetyReport.reporter_email.like(here)
        | main.SafetyReport.reported_email.like(here)
        | (main.SafetyReport.reporter_email == main.ANONYMOUS_ACTOR))]
    session.query(main.SafetyEvidence).filter(
        main.SafetyEvidence.report_id.in_(reports)).delete()
    session.query(main.SafetyReport).filter(
        main.SafetyReport.id.in_(reports)).delete()
    session.query(main.MediaDeletionJob).delete()
    session.query(main.User).filter_by(email="admin@deletion.test").delete()
    unowned = [i for (i,) in session.query(main.ConnectGroup.id).filter(
        main.ConnectGroup.created_by_id.is_(None))]
    session.query(main.ConnectGroupMessageLike).filter(
        main.ConnectGroupMessageLike.message_id.in_(
            session.query(main.ConnectGroupMessage.id).filter(
                main.ConnectGroupMessage.group_id.in_(unowned)))).delete(
                    synchronize_session=False)
    for table in (main.ConnectGroupMessage, main.ConnectGroupKey,
                  main.ConnectGroupMember):
        session.query(table).filter(table.group_id.in_(unowned)).delete(
            synchronize_session=False)
    session.query(main.ConnectGroup).filter(
        main.ConnectGroup.id.in_(unowned)).delete()
    session.commit()


@pytest.fixture(autouse=True)
def _fresh_sign_in(db):
    """Signing in is rationed for the whole process."""
    def forget():
        main.AccessGuardMiddleware._auth_hits.clear()
        main._LOGIN_FAILURES.clear()
        main._TOKEN_VERSIONS.clear()
        main._report_hits.clear()
    forget()
    yield
    forget()
    _clean(db)


# ── Deleting, suspending, coming back, erasing ───────────────────────────────

def _ask_deletion(person):
    """The app's own route, with the token the phone holds."""
    answer = client.post("/api/app/deletion-requests", headers=_headers(person),
                         json={"user_name": person.name, "email": person.email,
                               "reason": "moving on"})
    assert answer.status_code == 200, answer.text
    assert answer.json()["restore_within_days"] == main.RESTORE_WINDOW_DAYS


def _as_admin(method, path, **body):
    """The answer to a request from the dashboard."""
    email = "admin@deletion.test"
    with main.SessionLocal() as session:
        if not session.query(main.User).filter_by(email=email).first():
            session.add(main.User(user_name="deletion_admin", email=email,
                                  password="x", role="Admin", status="Active",
                                  joined="2026-01-01"))
            session.commit()
    token = main.create_session_token(email, amr="otp")
    answer = client.request(method, f"/api/admin/{path}",
                            headers={"authorization": f"Bearer {token}"},
                            **({"json": body} if body else {}))
    assert answer.status_code == 200, answer.text
    return answer.json()


def _delete_from_the_dashboard(person):
    _as_admin("DELETE", f"users/{person.id}")


def _set_status(person, status):
    _as_admin("PUT", f"users/{person.id}/status", status=status)


def _with_password(db, person):
    db.query(main.User).filter_by(id=person.id).update(
        {"password": main.get_password_hash(PASSWORD)})
    db.commit()


def _sign_in(db, person):
    """Come back with the password, to one's groups."""
    answer = client.post("/api/auth/login", json={"email": person.email,
                                                  "password": PASSWORD})
    assert answer.status_code == 200, answer.text
    groups = client.get("/api/connect/groups", headers={
        "authorization": f"Bearer {answer.json()['token']}"})
    assert groups.status_code == 200, groups.text
    _forget_revoked(db, person)


def _forget_revoked(db, person):
    """The helpers sign their requests with the first session an account ever
    had, which deleting or suspending it ended for good. Bring that back, for
    somebody whose account is."""
    db.rollback()
    db.query(main.User).filter_by(id=person.id).update({"token_version": 0})
    db.commit()
    main._TOKEN_VERSIONS.clear()


def _account_status(db, person):
    db.rollback()
    return db.query(main.User.status).filter_by(id=person.id).scalar()


def _record(session, person):
    session.rollback()
    return (session.query(main.DeletedAccount).filter_by(user_id=person.id)
            .order_by(main.DeletedAccount.id.desc()).populate_existing()
            .first())


def _erase(session, person):
    """What the sweep does to this account alone once its 30 days are over."""
    if _record(session, person) is None:
        _ask_deletion(person)
    _record(session, person).restore_until = (
        datetime.now(timezone.utc) - timedelta(minutes=1)).isoformat()
    session.commit()
    record = main._lock_deletion_record(
        session, _record(session, person).id, person.id)
    counts = main._erase_deleted_account(session, record, person.id, via="test")
    assert counts is not None and counts["users"] == 1
    return counts


def _heal():
    """The daily sweep's own step, however the day's other work goes."""
    with main.SessionLocal() as session:
        return main.give_groups_an_admin(session)


@pytest.fixture(params=["sqlite", pytest.param("postgres", marks=pg_only)])
def anywhere(request, db, monkeypatch):
    """A session on either database, which the routes then use too."""
    if request.param == "sqlite":
        yield db
        return
    factory = request.getfixturevalue("PG")
    monkeypatch.setattr(main, "SessionLocal", factory)
    with factory() as session:
        yield session
        _clean(session)


# ── Deleting an account ──────────────────────────────────────────────────────

@pytest.mark.parametrize("delete", [_ask_deletion, _delete_from_the_dashboard])
def test_delete_of_the_only_admin_makes_the_longest_standing_member_one(
        db, told, delete):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    _joined(db, (group, asha), (group, cy), (group, ben))
    told.clear()
    delete(asha)
    assert _account_status(db, asha) == "Deleted"
    assert _admins(db, group) == {asha.id, cy.id}
    assert _events(db, group)[-1] == ("made_admin", cy.id)
    # Whoever is left has their open app read the group again, once.
    assert told.heard("group_changed") == _of(ben, cy)
    # Cy can do now what only an admin can.
    assert _rename(cy, group).status_code == 200


def test_delete_of_one_of_two_admins_makes_nobody_new_one(db, told):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    assert _set_role(asha, group, ben, "admin").status_code == 200
    before = _events(db, group)
    told.clear()
    _ask_deletion(asha)
    assert _admins(db, group) == {asha.id, ben.id}
    assert _events(db, group) == before          # nor does the chat say so
    assert told.heard("group_changed") == _of(ben, cy)


def test_delete_closes_what_is_said_next_to_the_deleted_accounts_key(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group, other = _made_by(db, asha, ben, cy), _made_by(db, asha, ben)
    version, keys = _keys(ben, group)
    assert version == 1
    _ask_deletion(ben)
    assert (_version(db, group), _version(db, other)) == (2, 2)
    # A phone still holding the old one is told to fetch the new one.
    late = _send(asha, group, _seal(keys["1"], "still there?"), 1)
    assert (late.status_code, late.json()) == KEY_CHANGED
    said = _sent(_talk(asha, group, "the boat leaves at six"))
    assert said["key_version"] == 2
    assert _opened(keys["1"], said["text"]) is None
    assert _opened(_keys(cy, group)[1]["2"],
                   said["text"]) == "the boat leaves at six"


def test_delete_takes_the_person_out_of_everything_the_others_see(db, told):
    asha = _person(db)
    ben, cy = _friend(db, asha, "Benedikt"), _friend(db, asha, "Cy")
    group, invited_to = _made_by(db, asha, ben, cy), _made_by(db, asha, cy)
    assert _send_invites(asha, invited_to, [ben]).status_code == 200
    mine = _sent(_talk(ben, group))["id"]
    phone = _headers(ben)                        # as it was signed in before
    _ask_deletion(ben)
    told.clear()

    seen = _details(asha, group)
    assert seen.json()["people"] == 2
    assert "Benedikt" not in seen.text and ben.handle not in seen.text
    assert ben.handle not in _details(asha, invited_to).text
    assert {g["people"] for g in _list(cy)["groups"]} == {2}
    line = [m for m in _page(asha, group)["messages"] if m["id"] == mine][0]
    assert line["sender"] is None
    old_bells = [r.id for r in _bells(db, ben)]
    _sent(_talk(asha, group))
    assert told.heard("group_message") == _of(asha, cy)
    assert ben.email not in told.pushed("group_message")
    assert [r.id for r in _bells(db, ben)] == old_bells

    for headers, refusals in ((phone, {401}), (_headers(ben), {401, 404})):
        for method, path in (("GET", ""), ("GET", f"/{group.ref}"),
                             ("GET", f"/{group.ref}/messages"),
                             ("POST", f"/{group.ref}/key"),
                             ("POST", f"/{invited_to.ref}/accept")):
            answer = client.request(method, f"/api/connect/groups{path}",
                                    headers=headers)
            assert answer.status_code in refusals, (path, answer.text)


def test_delete_asks_little_of_somebody_in_no_group(db):
    asha, ben = _person(db), _person(db, "Ben")
    _made_by(db, ben)
    sent = []

    def note(conn, cursor, statement, *rest):
        # Not the question whether a photo is in use, which asks every table.
        if "connect_group" in statement and "app_config" not in statement:
            sent.append(statement)

    event.listen(main.engine, "before_cursor_execute", note)
    try:
        _ask_deletion(asha)
        assert len(sent) == 1, sent
        sent.clear()
        with main.SessionLocal() as session:
            _erase(session, asha)
        # Which groups there are, and what was counted against the limits.
        assert len(sent) == 2, sent
    finally:
        event.remove(main.engine, "before_cursor_execute", note)


def test_delete_leaves_a_closed_group_as_it_is(db, told):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    assert _close(asha, group).status_code == 200
    before = (_version(db, group), _events(db, group), _admins(db, group))
    told.clear()
    _ask_deletion(asha)
    assert (_version(db, group), _events(db, group),
            _admins(db, group)) == before
    assert told.live == []


# ── ...and restoring it ──────────────────────────────────────────────────────

def test_restore_brings_back_the_membership_and_what_they_could_read(db):
    asha = _person(db)
    ben = _friend(db, asha)
    _with_password(db, asha)
    group = _made_by(db, asha, ben)
    mine = _sent(_talk(asha, group, "before I went"))["id"]
    theirs = _sent(_talk(ben, group, "do not go"))["id"]
    _ask_deletion(asha)
    away = _sent(_talk(ben, group, "she is away"))["id"]
    assert [m["sender"] for m in _page(ben, group)["messages"]
            if m["id"] == mine] == [None]

    _sign_in(db, asha)
    assert _account_status(db, asha) == "Active"
    # Ben took over meanwhile. They run it together now.
    assert _admins(db, group) == {asha.id, ben.id}
    assert _listed(asha)["role"] == "admin"
    assert _details(ben, group).json()["people"] == 2
    page = {m["id"]: m for m in _page(asha, group)["messages"]}
    assert {mine, theirs, away} <= set(page)
    assert page[mine]["mine"] is True
    assert page[mine]["sender"]["public_id"] == asha.handle
    keys = _keys(asha, group)[1]
    for number, words in ((mine, "before I went"), (away, "she is away")):
        shown = page[number]
        assert _opened(keys[str(shown["key_version"])], shown["text"]) == words
    assert _talk(asha, group).status_code == 200


def test_restore_of_the_only_member_finds_the_group(db):
    asha = _person(db)
    _with_password(db, asha)
    group = _made_by(db, asha)
    said = _sent(_talk(asha, group))["id"]
    _ask_deletion(asha)
    assert _heal() == 0                          # there is nobody to run it
    _sign_in(db, asha)
    assert _listed(asha)["role"] == "admin"
    assert said in [m["id"] for m in _page(asha, group)["messages"]]


def test_restore_of_a_member_whose_admin_is_away_makes_them_admin(db):
    """Both were away. Asha, who is still their only admin, may never return."""
    asha = _person(db)
    ben = _friend(db, asha)
    _with_password(db, ben)
    group = _made_by(db, asha, ben)
    _ask_deletion(ben)
    _ask_deletion(asha)
    assert _admins(db, group) == {asha.id}
    _sign_in(db, ben)
    assert _admins(db, group) == {asha.id, ben.id}
    assert _rename(ben, group).status_code == 200


# ── ...and suspending it ─────────────────────────────────────────────────────

def _suspend_by_hand(person):
    _set_status(person, "Suspended")
    return lambda: _set_status(person, "Active")


def _suspend_by_decision(person):
    action = _as_admin("POST", "safety/actions", subject_email=person.email,
                       kind="suspended", category="other", duration_days=3,
                       reason="Repeated abuse of other people.")["action"]
    return lambda: _as_admin("POST", f"safety/actions/{action['id']}/revoke",
                             reason="Looked at again")


def _suspend_from_a_case(person):
    """...about a photo of theirs."""
    with main.SessionLocal() as session:
        case = main.PhotoReport(reporter_id=person.id, owner_id=person.id,
                                reason="other", status="Open",
                                place_name="Skye", created_at=main._now_str())
        session.add(case)
        session.commit()
        number = case.id
    _as_admin("POST", f"cases/{number}/account-action", kind="suspended",
              days=3, message="Repeated abuse of other people.")
    with main.SessionLocal() as session:
        main._delete_case_children(session, [number])
        session.query(main.PhotoReport).filter_by(id=number).delete()
        session.commit()
    return lambda: _set_status(person, "Active")


def _suspend_until_it_ends(person):
    """...by itself, as the daily sweep finds."""
    _suspend_by_decision(person)

    def ends():
        with main.SessionLocal() as session:
            session.query(main.ModerationAction).filter_by(
                subject_email=person.email).update(
                    {"expires_at": "2026-01-01T00:00:00"})
            session.commit()
            assert main.lift_ended_suspensions(session) >= 1
    return ends


@pytest.mark.parametrize("suspend", [
    _suspend_by_hand, _suspend_by_decision, _suspend_from_a_case,
    _suspend_until_it_ends])
def test_suspend_gives_the_group_an_admin_and_no_new_key(db, told, suspend):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    told.clear()
    back = suspend(asha)
    assert _account_status(db, asha) == "Suspended"
    assert _admins(db, group) == {asha.id, ben.id}
    assert _version(db, group) == 1
    assert told.heard("group_changed") == _of(ben)
    assert _details(ben, group).json()["people"] == 1

    # Now the other one is away as well, so that nobody is left to run it...
    assert _set_role(ben, group, ben, "member").status_code == 409
    _set_member(db, group, asha, role="member")
    _set_status(ben, "Suspended")
    # ...until the first is back.
    back()
    assert _account_status(db, asha) == "Active"
    _forget_revoked(db, asha)
    assert _admins(db, group) == {asha.id, ben.id}
    assert _details(asha, group).json()["role"] == "admin"
    assert _version(db, group) == 1


# ── ...finding that Connect is not open to it ────────────────────────────────

def _correct_birth_date(person, dob):
    _as_admin("PUT", f"users/{person.id}/dob", dob=dob)


def _years_ago(years, days=0):
    today = datetime.now()
    return (today.replace(year=today.year - years, day=min(today.day, 28))
            + timedelta(days=days)).strftime("%Y-%m-%d")


def test_under_age_is_neither_shown_nor_told_nor_in_charge(db, told):
    """Every route already refuses them, so they could not even leave."""
    asha, ben = _person(db), _person(db, "Ben")
    cy = _friend(db, asha, "Cy")
    _match(db, asha, ben)
    _match(db, ben, cy)
    group = _made_by(db, asha, ben)
    assert _send_invites(asha, group, [cy]).status_code == 200
    told.clear()

    _correct_birth_date(asha, _years_ago(15))
    assert _details(asha, group).status_code == 403
    assert _admins(db, group) == {asha.id, ben.id}
    assert told.heard("group_changed") == _of(ben)
    seen = _details(ben, group).json()
    assert [m["name"] for m in seen["members"]] == ["Ben"]
    assert seen["people"] == _listed(ben)["people"] == 1
    assert _listed(ben)["last_message"]["sender_name"] == "Ben"
    told.clear()
    _sent(_talk(ben, group))
    assert told.heard("group_message") == _of(ben)
    assert not told.pushes and not _bells(db, asha, "group_message")

    # An invitation: nothing more is heard of it either.
    _correct_birth_date(cy, _years_ago(15))
    assert _details(ben, group).json()["invited"] == []

    # It was the correction that was wrong.
    _correct_birth_date(asha, "1990-04-17")
    assert _details(asha, group).json()["role"] == "admin"
    assert _details(ben, group).json()["people"] == 2


def test_under_age_cannot_be_invited(db):
    asha = _person(db)
    ben = _friend(db, asha, "Ben")
    group = _made_by(db, asha)
    _correct_birth_date(ben, _years_ago(17))
    assert _send_invites(asha, group, [ben]).status_code == 400
    _correct_birth_date(ben, _years_ago(19))
    assert _send_invites(asha, group, [ben]).status_code == 200


@pytest.mark.parametrize("dob", [
    None, "", "not a date", "1990-04-17", _years_ago(18), _years_ago(18, 1),
    _years_ago(18, -1), _years_ago(18, 40), _years_ago(13)])
def test_under_age_is_what_the_rest_of_connect_calls_it(db, dob):
    person = _person(db, dob=dob)
    takes_part = db.query(main.User.id).filter(
        main.User.id == person.id, main._takes_part()).first() is not None
    assert takes_part is not main._too_young_for_connect(db, person.email)


# ── ...and blocking somebody it had invited ──────────────────────────────────

def _block_in_connect(blocker, blocked):
    answer = client.post("/api/connect/block", headers=_headers(blocker),
                         json={"blocker_email": blocker.email,
                               "blocked_id": blocked.handle})
    assert answer.json() == {"status": "blocked"}, answer.text


def test_block_made_offline_takes_them_back_too(db, monkeypatch):
    asha = _person(db)
    ben = _friend(db, asha, "Ben")
    assert _send_invites(asha, _made_by(db, asha), [ben]).status_code == 200
    monkeypatch.setattr(main, "_key_owner", lambda session, key: ben.email)
    key = uuid.uuid4().hex * 2
    answer = client.post("/api/nearby/blocks", headers=_headers(asha),
                         json={"blocks": [{"key": key}]})
    assert answer.json()["stored"] == 1, answer.text
    assert _list(ben)["invitations"] == []
    db.query(main.NearbyBlock).filter_by(blocked_key=key).delete()
    db.commit()


def test_block_takes_back_what_the_blocker_had_invited_them_to(db, told):
    asha = _person(db)
    ben, cy = _friend(db, asha, "Ben"), _friend(db, asha, "Cy")
    _match(db, ben, cy)
    mine, joined = _made_by(db, asha), _made_by(db, asha, ben)
    from_cy, from_ben = _made_by(db, cy), _made_by(db, ben)
    assert _send_invites(asha, mine, [ben, cy]).status_code == 200
    assert _send_invites(cy, from_cy, [ben]).status_code == 200
    assert _send_invites(ben, from_ben, [asha]).status_code == 200
    told.clear()

    _block_in_connect(asha, ben)
    assert [i["ref"] for i in _list(ben)["invitations"]] == [from_cy.ref]
    assert _answer(ben, mine, "accept").status_code == 404
    assert told.heard("group_changed") == _of(asha, ben)
    assert [i["ref"] for i in _list(cy)["invitations"]] == [mine.ref]
    # Neither leaves a group they are both in, and what Ben sent is Asha's to
    # answer.
    assert _details(ben, joined).json()["people"] == 2
    assert [(i["ref"], i["has_blocked"]) for i in _list(asha)["invitations"]
            ] == [(from_ben.ref, True)]
    told.clear()
    _block_in_connect(asha, ben)             # a retry
    assert not told.live


def test_block_stays_when_the_invitations_cannot_be_taken_back(db, monkeypatch):
    asha = _person(db)
    ben = _friend(db, asha, "Ben")
    assert _send_invites(asha, _made_by(db, asha), [ben]).status_code == 200

    def fails(*_):
        raise RuntimeError("no connection")

    monkeypatch.setattr(main, "_lock_group", fails)
    _block_in_connect(asha, ben)
    db.rollback()
    assert db.query(main.ConnectBlock).filter_by(
        blocker_email=asha.email, blocked_email=ben.email).count() == 1


# ── When the group's part of it fails ────────────────────────────────────────

def test_delete_is_done_even_when_the_group_cannot_be_put_right(
        db, monkeypatch, caplog):
    """The sweep puts it right later. A second group is not held up by it."""
    asha = _person(db)
    ben = _friend(db, asha)
    broken, fine = _made_by(db, asha, ben), _made_by(db, asha, ben)
    ensure = main._ensure_admin

    def fails(session, group, *rest):
        if group.id == broken.id:
            raise RuntimeError(f"about {asha.email}")
        return ensure(session, group, *rest)

    monkeypatch.setattr(main, "_ensure_admin", fails)
    with caplog.at_level(logging.ERROR):
        _ask_deletion(asha)
    assert _account_status(db, asha) == "Deleted"
    assert _record(db, asha) is not None
    assert (_admins(db, broken), _version(db, broken)) == ({asha.id}, 1)
    assert (_admins(db, fine), _version(db, fine)) == ({asha.id, ben.id}, 2)
    assert "RuntimeError" in caplog.text
    assert asha.email not in caplog.text

    assert _heal() == 0                          # still failing, and no worse
    monkeypatch.setattr(main, "_ensure_admin", ensure)
    assert _heal() == 1
    assert _admins(db, broken) == {asha.id, ben.id}
    assert _heal() == 0
    assert _events(db, broken).count(("made_admin", ben.id)) == 1


def test_sweep_is_part_of_the_daily_one_and_works_in_batches(db, monkeypatch):
    asha, zoe = _person(db), _person(db, "Zoe")
    groups = []
    for _ in range(5):
        ben = _friend(db, asha)
        groups.append((_made_by(db, asha, ben), ben))
    closed = _made_by(db, asha, _friend(db, asha))
    assert _close(asha, closed).status_code == 200
    alone = _made_by(db, asha)
    healthy = _made_by(db, zoe)
    # As a crash right after the deletion was saved would leave them.
    db.query(main.User).filter_by(id=asha.id).update({"status": "Deleted"})
    db.commit()
    monkeypatch.setattr(main, "_GROUPS_AT_ONCE", 2)
    with main.SessionLocal() as session:
        result = main.run_deletion_maintenance(session)
    assert result["groups_given_admin"] == 5
    for group, friend in groups:
        assert _admins(db, group) == {asha.id, friend.id}
    for group, admin in ((closed, asha), (alone, asha), (healthy, zoe)):
        assert _admins(db, group) == {admin.id}


def _closed_for(session, group, **ago):
    session.query(main.ConnectGroup).filter_by(id=group.id).update({
        "closed_at": (datetime.now() - timedelta(**ago)).strftime(
            "%Y-%m-%d %H:%M:%S")})
    session.commit()


def _emptied_for(session, group, **ago):
    """As if its last member had left it that long ago."""
    assert session.query(main.ConnectGroup).filter(
        main.ConnectGroup.id == group.id,
        main.ConnectGroup.emptied_at.isnot(None)).update({
            "emptied_at": (datetime.now() - timedelta(**ago)).strftime(
                "%Y-%m-%d %H:%M:%S")}, synchronize_session=False) == 1
    session.commit()


def _rows_of(session, group):
    """How many rows of any kind are left of this group."""
    session.rollback()
    msg = main.ConnectGroupMessage
    return (sum(session.query(t).filter(t.group_id == group.id).count()
                for t in (msg, main.ConnectGroupKey, main.ConnectGroupMember))
            + session.query(main.ConnectGroup).filter_by(id=group.id).count())


def test_sweep_erases_a_group_a_month_after_it_was_closed(db, storage,
                                                          monkeypatch):
    c = _shared_group(db, storage)
    recent, still_open = _made_by(db, c.asha), _made_by(db, c.asha)
    broken = _made_by(db, c.asha)
    assert _report(c.asha, c.group, c.first["id"]).status_code == 200
    for group in (c.group, recent, broken):
        assert _close(c.asha, group).status_code == 200
    _closed_for(db, broken, days=40)
    _closed_for(db, c.group, days=30, minutes=1)
    _closed_for(db, recent, days=29, hours=23)

    erase = main._erase_group

    def fails_for_one(session, group):
        if group.id == broken.id:
            raise RuntimeError("no connection")
        return erase(session, group)

    monkeypatch.setattr(main, "_erase_group", fails_for_one)
    with main.SessionLocal() as session:
        result = main.run_deletion_maintenance(session)
    assert result["closed_groups_erased"] == 1
    assert _rows_of(db, c.group) == 0
    assert db.query(main.ConnectGroupMessageLike).filter_by(
        message_id=c.first["id"]).count() == 0
    assert db.query(main.MediaDeletionJob).filter(
        main.MediaDeletionJob.reason == "group_erased",
        main.MediaDeletionJob.all_keys.contains(
            os.path.basename(c.photo))).count() == 1
    # What was reported outlives it.
    assert db.query(main.SafetyReport).filter_by(group_id=c.group.id).count() == 1
    for group in (recent, still_open, broken):
        assert _rows_of(db, group) > 0

    # The one that failed is there for the next day.
    monkeypatch.setattr(main, "_erase_group", erase)
    with main.SessionLocal() as session:
        assert main.erase_closed_groups(session) == 1
        assert main.erase_closed_groups(session) == 0
    assert _rows_of(db, broken) == 0


@pg_only
def test_sweep_finds_them_by_index(PG):
    """Every group is asked about, but nothing is read from end to end."""
    with PG() as session:
        session.execute(text(
            # As wide as a real account's row, or reading all would be cheap.
            "INSERT INTO users (user_name, email, status, address) SELECT 'p' || n,"
            " 'p' || n || '@many.test', 'Active', repeat('12 Hill Road ', 30)"
            " FROM generate_series(1, 20000) n"))
        first = session.execute(text(
            "SELECT min(id) FROM users WHERE email LIKE '%@many.test'")).scalar()
        session.execute(text(
            "INSERT INTO connect_groups (ref, key_version) SELECT 'many' || n, 1"
            " FROM generate_series(1, 10000) n"))
        group = session.execute(text("SELECT min(id) FROM connect_groups"
                                     " WHERE ref LIKE 'many%'")).scalar()
        session.execute(text(
            "INSERT INTO connect_group_members (group_id, user_id, role, status)"
            " SELECT :g + n, :u + (n * 7 + k) % 20000,"
            " CASE k WHEN 0 THEN 'admin' ELSE 'member' END, 'active'"
            " FROM generate_series(0, 9999) n, generate_series(0, 4) k"),
            {"g": group, "u": first})
        for table in ("users", "connect_groups", "connect_group_members"):
            session.execute(text(f"ANALYZE {table}"))
        asked = main._groups_without_admin(session, 0).statement
        plan = "\n".join(session.execute(text("EXPLAIN ANALYZE " + str(
            asked.compile(session.get_bind(), compile_kwargs={
                "literal_binds": True})))).scalars())
        session.rollback()
    assert "Seq Scan" not in plan, plan


# ── Erasing an account ───────────────────────────────────────────────────────

def _group_tables():
    return [t for t in main.Base.metadata.sorted_tables
            if t.name.startswith("connect_group")]


def _naming_columns():
    """Every column of the group tables that names an account."""
    return [c for t in _group_tables() for c in t.columns
            if any(k.column.table.name == "users" for k in c.foreign_keys)]


def _traces(session, uid, *words):
    """Everywhere in the group tables that this account or one of these texts
    can still be found: every column of every row."""
    session.rollback()
    found = []
    for table in _group_tables():
        for row in session.execute(table.select()).mappings():
            for column, value in row.items():
                if value == uid or any(w in str(value) for w in words):
                    found.append((table.name, column, value))
    return found


def _numbered(session, name="Zebedee", **account):
    """Somebody whose account number is like no other number in the database."""
    return _person(session, name, id=700_000_000 + int(uuid.uuid4().hex[:6], 16),
                   **account)


def _shared_group(session, storage):
    """Three people who did everything to do in a group. Zebedee made it, and
    named it, and set its photo; Asha and Ben stay."""
    zeb = _numbered(session)
    asha, ben = _friend(session, zeb, "Asha"), _friend(session, zeb, "Ben")
    _match(session, asha, ben)
    cy = _friend(session, zeb, "Cy")
    group = _made_by(session, zeb, asha, ben)
    assert _set_role(zeb, group, asha, "admin").status_code == 200
    assert _send_invites(zeb, group, [cy]).status_code == 200
    assert _rename(zeb, group, "Harris in June").status_code == 200
    photo = _set_photo(zeb, group)
    assert photo.status_code == 200, photo.text
    first = _sent(_talk(zeb, group, "zeb says one"))
    hers = _sent(_talk(asha, group, "asha answers", reply_to_id=first["id"]))
    second = _sent(_talk(zeb, group, "zeb says two", reply_to_id=hers["id"]))
    for person, message in ((asha, first), (ben, first), (zeb, first),
                            (zeb, hers), (ben, hers)):
        assert _like(person, group, message["id"]).status_code == 200
    return SimpleNamespace(
        zeb=zeb, asha=asha, ben=ben, cy=cy, group=group,
        first=first, hers=hers, second=second, photo=photo.json()["photo_url"])


def test_erase_leaves_no_trace_of_them_and_everything_of_the_others(
        anywhere, storage):
    session = anywhere
    c = _shared_group(session, storage)
    zeb, asha, ben, group = c.zeb, c.asha, c.ben, c.group
    kept = _message(session, c.hers["id"])
    sent_at = _message(session, c.first["id"])["created_at"]
    words = [zeb.email, zeb.name, zeb.handle, zeb.photo, c.photo,
             c.first["text"], c.second["text"], c.first["client_id"],
             c.second["client_id"], *_files_of(c.photo)]
    assert _traces(session, zeb.id, *words)      # so that it can find them
    assert _files_of(c.photo) <= set(storage.files)
    unread = _listed(ben)["unread"]

    counts = _erase(session, zeb)

    assert _traces(session, zeb.id, *words) == []
    assert {k: n for k, n in counts.items() if "group" in k} == {
        "connect_group_message_likes": 4,        # two on theirs, two by them
        "connect_group_messages_blanked": 2,
        "connect_group_lines_unnamed": 3,        # created, renamed, photo
        "connect_group_members": 1,
        "connect_group_invites_unnamed": 3,      # Asha, Ben and Cy
        "connect_group_actions": 4,              # the group, three invited
        "connect_groups_unnamed": 1}

    # What anybody else wrote or liked is as it was.
    assert _message(session, c.hers["id"]) == kept
    page = _page(ben, group)
    shown = {m["id"]: m for m in page["messages"]}
    hers = shown[c.hers["id"]]
    assert (hers["text"], hers["likes"], hers["liked"]) == (
        c.hers["text"], 1, True)
    assert hers["sender"]["public_id"] == asha.handle
    # What she answered is still there to be answered, and says no more.
    assert hers["reply_to_id"] == c.first["id"]
    for number in (c.first["id"], c.second["id"]):
        assert shown[number]["deleted"] is True
        assert {shown[number][k] for k in (
            "text", "sender", "key_version", "client_id", "edited_at",
            "reply_to_id")} == {None}
        assert (shown[number]["likes"], shown[number]["encrypted"]) == (0, False)
    assert shown[c.first["id"]]["created_at"] == sent_at
    lines = [m for m in page["messages"] if m["kind"] == "system"]
    assert [(m["text"], (m["subject"] or {}).get("public_id"))
            for m in lines] == [("joined", ben.handle),
                                ("made_admin", asha.handle),
                                ("renamed", None), ("photo", None)]
    # Two were Zebedee's, and are no longer waiting to be read.
    assert _listed(ben)["unread"] == unread - 2

    # The name is the group's own. The photo was theirs, and goes with it.
    told_now = _details(asha, group).json()
    assert (told_now["name"], told_now["photo_url"], told_now["people"]) == (
        "Harris in June", None, 2)
    assert _admins(session, group) == {asha.id}
    session.rollback()
    (job,) = [j for j in session.query(main.MediaDeletionJob)
              if _files_of(c.photo) & set(json.loads(j.all_keys))]
    assert job.reason == "account_purge"
    assert job.deleted_account_id == _record(session, zeb).id
    assert (_files_of(c.photo) | _files_of(zeb.photo)) <= set(
        json.loads(job.all_keys))
    main.run_media_deletion_jobs(session)
    assert not _files_of(c.photo) & set(storage.files)
    # Whoever they invited still is, by nobody any more.
    (invitation,) = _list(c.cy)["invitations"]
    assert (invitation["ref"], invitation["invited_by"]) == (group.ref, None)


def test_erase_shows_a_reply_to_what_they_said_as_a_reply_to_nothing(db,
                                                                     storage):
    c = _shared_group(db, storage)
    _erase(db, c.zeb)
    # On a page of its own, so that what it answers is sent along with it.
    page = _page(c.ben, c.group, f"?after={c.hers['id'] - 1}&limit=1")
    (answer,) = page["messages"]
    assert answer["reply_to_id"] == c.first["id"]
    quoted = page["replies"][str(c.first["id"])]
    assert (quoted["deleted"], quoted["text"], quoted["sender"]) == (
        True, None, None)


def test_erase_leaves_a_photo_that_somebody_else_set(db, storage):
    c = _shared_group(db, storage)
    photo = _set_photo(c.asha, c.group).json()["photo_url"]
    _erase(db, c.zeb)
    assert _photo_of(db, c.group) == (photo, c.asha.id)
    main.run_media_deletion_jobs(db)
    assert _files_of(photo) <= set(storage.files)


def test_erase_of_a_message_already_deleted_keeps_when_it_was(db, storage):
    c = _shared_group(db, storage)
    db.query(main.ConnectGroupMessage).filter_by(id=c.first["id"]).update(
        {"deleted_at": "2026-02-03 04:05:06", "text": None})
    db.commit()
    _erase(db, c.zeb)
    assert _message(db, c.first["id"])["deleted_at"] == "2026-02-03 04:05:06"
    assert _message(db, c.second["id"])["deleted_at"]


def test_erase_of_the_only_member_erases_the_group_and_its_photo(
        anywhere, storage, told):
    session = anywhere
    zeb = _numbered(session)
    ben = _friend(session, zeb, "Ben")
    group = _made_by(session, zeb, ben)
    photo = _set_photo(zeb, group).json()["photo_url"]
    _sent(_talk(ben, group, "one more photo"))
    # Set by somebody who has left since: still the group's, so it goes too.
    session.query(main.ConnectGroup).filter_by(id=group.id).update(
        {"photo_set_by_id": ben.id})
    session.commit()
    assert _leave(ben, group).status_code == 200
    # Or the group would stay for him to read (test_groups_kept.py).
    assert client.delete(f"/api/connect/groups/{group.ref}/kept",
                         headers=_headers(ben)).status_code == 200
    cy = _friend(session, zeb, "Cy")
    assert _send_invites(zeb, group, [cy]).status_code == 200
    assert _stored(session, group) and _bells(session, cy, "group_invite")
    _ask_deletion(zeb)
    told.clear()
    counts = _erase(session, zeb)
    assert counts["connect_groups"] == 1
    session.rollback()
    assert session.query(main.ConnectGroup).filter_by(id=group.id).count() == 0
    for table in (main.ConnectGroupMessage, main.ConnectGroupKey,
                  main.ConnectGroupMember):
        assert session.query(table).filter_by(group_id=group.id).count() == 0
    # An invitation to it goes from the phone and from the bell.
    assert _list(cy) == {"groups": [], "invitations": [], "kept": []}
    assert told.heard("group_changed") == _of(cy)
    assert _bells(session, cy, "group_invite") == []
    main.run_media_deletion_jobs(session)
    assert not _files_of(photo) & set(storage.files)
    assert session.query(main.MediaDeletionJob).filter(
        main.MediaDeletionJob.all_keys.contains(
            main.media_object_keys(photo)[0])).count() == 1


def test_erase_keeps_a_group_for_somebody_who_may_still_come_back(db):
    zeb = _numbered(db)
    ben = _friend(db, zeb, "Ben")
    _with_password(db, ben)
    group = _made_by(db, zeb, ben)
    said = _sent(_talk(ben, group))["id"]
    _ask_deletion(ben)
    _ask_deletion(zeb)
    _erase(db, zeb)
    assert _admins(db, group) == {ben.id}
    _sign_in(db, ben)
    assert _listed(ben)["role"] == "admin"
    assert said in [m["id"] for m in _page(ben, group)["messages"]]


def test_erase_of_somebody_only_invited_or_long_gone(db, told):
    zeb = _numbered(db)
    asha = _friend(db, zeb, "Asha")
    invited, left = _made_by(db, asha), _made_by(db, asha, zeb)
    assert _send_invites(asha, invited, [zeb]).status_code == 200
    said = _sent(_talk(zeb, left))["id"]
    assert _leave(zeb, left).status_code == 200
    version = _version(db, left)
    _ask_deletion(zeb)
    told.clear()
    counts = _erase(db, zeb)
    # What she still has on her screen of either has changed.
    assert told.heard("group_changed") == _of(asha, asha)
    assert counts["connect_group_members"] == 2
    assert _traces(db, zeb.id) == []
    assert _message(db, said)["deleted_at"]
    assert _admins(db, invited) == _admins(db, left) == {asha.id}
    assert (_version(db, invited), _version(db, left)) == (1, version)
    assert _details(asha, invited).json()["invited"] == []


def test_erase_reaches_into_a_closed_group(db, storage):
    c = _shared_group(db, storage)
    assert _close(c.zeb, c.group).status_code == 200
    lines = len(_events(db, c.group))
    _erase(db, c.zeb)
    assert _traces(db, c.zeb.id, c.first["text"], c.photo) == []
    assert len(_events(db, c.group)) == lines    # and nobody is put in charge
    assert _message(db, c.hers["id"])["text"] == c.hers["text"]


def test_erase_gives_a_group_with_only_members_an_admin(db):
    """Were the first step to have failed, this one would still not leave a
    group nobody can run."""
    zeb = _numbered(db)
    ben = _friend(db, zeb, "Ben")
    group = _made_by(db, zeb, ben)
    _ask_deletion(zeb)
    _set_member(db, group, ben, role="member")
    _erase(db, zeb)
    assert _admins(db, group) == {ben.id}


def _group_of(session, admin, *members):
    """A group straight into the tables, past the limit of ten a day."""
    group = main.ConnectGroup(ref=uuid.uuid4().hex, name="Skye in May",
                              created_by_id=admin.id, name_set_by_id=admin.id,
                              created_at=main._now_str())
    session.add(group)
    session.flush()
    for person in (admin, *members):
        session.add(main.ConnectGroupMember(
            group_id=group.id, user_id=person.id, status="active",
            role="admin" if person is admin else "member",
            first_message_id=1, first_key_version=1,
            joined_at=main._now_str()))
    session.commit()
    return group


def test_erase_twice_changes_nothing_the_second_time(db, storage):
    c = _shared_group(db, storage)
    _erase(db, c.zeb)

    def everything():
        db.rollback()
        return [db.execute(t.select()).all() for t in _group_tables()]

    before = everything()
    counts = main.purge_personal_data(db, c.zeb.email, c.zeb.id)
    assert not [k for k in counts if "group" in k]
    assert everything() == before


def test_erase_that_fails_leaves_the_groups_as_they_were(db, storage,
                                                         monkeypatch):
    c = _shared_group(db, storage)
    _ask_deletion(c.zeb)

    def everything():
        with main.SessionLocal() as session:
            return [session.execute(t.select()).all() for t in _group_tables()]

    before = everything()
    monkeypatch.setattr(main, "enqueue_media_deletion",
                        lambda *a, **k: 1 / 0)
    with pytest.raises(ZeroDivisionError):
        _erase(db, c.zeb)
    db.rollback()
    assert everything() == before


def test_erase_takes_the_bell_rows_of_an_older_address(db):
    """A bell row about a group is kept under the address as the account spells
    it, which on an old account may not be in lower case."""
    zeb = _numbered(db)
    asha = _friend(db, zeb, "Asha")
    spelt = zeb.email.capitalize()
    db.query(main.User).filter_by(id=zeb.id).update({"email": spelt})
    db.commit()
    zeb.email = spelt
    group = _made_by(db, asha)
    assert _send_invites(asha, group, [zeb]).status_code == 200
    assert len(_bells(db, zeb, "group_invite")) == 1
    _ask_deletion_of(db, zeb)
    _erase(db, zeb)
    assert _bells(db, zeb) == []


def _ask_deletion_of(session, person):
    """Without the route, which looks an address up in lower case."""
    main._soft_delete_account(session, session.query(main.User).filter_by(
        id=person.id).one())


def test_erase_follows_the_rule_for_reports(db, storage):
    """Those about them go, evidence and all. Those they made stay, unsigned:
    what they say is about somebody else."""
    c = _shared_group(db, storage)
    for answer in (_report(c.asha, c.group, c.first["id"]),
                   _report_group(c.ben, c.group, "photo"),
                   _report(c.zeb, c.group, c.hers["id"])):
        assert (answer.status_code, answer.json()) == (
            200, {"status": "received"})
    about = [r.id for r in db.query(main.SafetyReport).filter_by(
        reported_email=c.zeb.email)]
    assert len(about) == 2
    _erase(db, c.zeb)
    db.rollback()
    assert db.query(main.SafetyReport).filter(
        main.SafetyReport.id.in_(about)).count() == 0
    assert db.query(main.SafetyEvidence).filter(
        main.SafetyEvidence.report_id.in_(about)).count() == 0
    (kept,) = db.query(main.SafetyReport).filter_by(
        reported_email=c.asha.email).all()
    assert (kept.reporter_email, kept.group_id) == (
        main.ANONYMOUS_ACTOR, c.group.id)
    assert _evidence(db, kept)[0][1] == "asha answers"


def test_erase_writes_nothing_of_a_group_into_the_five_year_record(db,
                                                                   storage):
    """Column by column, against somebody who was never in one."""
    c = _shared_group(db, storage)
    nobody = _numbered(db, "Yolanda")
    for person in (c.zeb, nobody):
        _erase(db, person)
    table = main.DeletedAccount.__table__
    assert {col.name for col in table.columns} == {
        "id", "user_id", "email", "user_name", "deleted_at",
        "coins_at_deletion", "granted_at_deletion", "paid_levels_at_deletion",
        "restored", "purged_at", "restore_until", "ledger_expires_at",
        "ledger_retired_at", "held_reason", "settlement_held_reason",
        "held_coins", "held_paid_levels"}
    own = {"id", "user_id", "email", "deleted_at", "purged_at",
           "restore_until", "ledger_expires_at"}
    with_groups, without = (
        dict(db.execute(table.select().where(
            table.c.user_id == person.id)).mappings().one())
        for person in (c.zeb, nobody))
    group = db.query(main.ConnectGroup).filter_by(id=c.group.id).one()
    for column, value in with_groups.items():
        if column not in own:
            assert value == without[column], column
        for text_ in (group.ref, group.name, c.photo, c.first["text"],
                      "zeb says one", c.asha.email, c.ben.email):
            assert text_ not in str(value), column
    assert (with_groups["user_id"], with_groups["email"]) == (
        c.zeb.id, c.zeb.email)
    for column in ("deleted_at", "purged_at", "restore_until",
                   "ledger_expires_at"):
        datetime.fromisoformat(with_groups[column])      # a time and no more


# ── On Postgres ──────────────────────────────────────────────────────────────

@pg_only
def test_erase_and_the_foreign_keys_agree(PG, monkeypatch, storage):
    """Deleting only the account, and letting Postgres follow the keys, comes
    to the same in every column that names one: the explicit writes are the
    same rule, for SQLite, which follows none."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as session:
        c = _shared_group(session, storage)

        def named():
            """{(table, column): {row id: whom it names}}"""
            return {(col.table.name, col.name): dict(session.execute(
                        col.table.select().with_only_columns(
                            col.table.c.id, col)).all())
                    for col in _naming_columns()}

        start = named()
        assert all(c.zeb.id in rows.values() for (_, column), rows
                   in start.items()), start
        session.execute(text("DELETE FROM connect_profiles WHERE user_id = :u"),
                        {"u": c.zeb.id})
        session.execute(text("DELETE FROM users WHERE id = :u"),
                        {"u": c.zeb.id})
        by_keys = named()
        session.rollback()
        main._erase_from_groups(session, c.zeb.id)
        by_hand = named()
        session.rollback()
        assert named() == start
        # The likes others gave to what they wrote go by hand alone.
        likes = ("connect_group_message_likes", "user_id")
        assert by_hand.pop(likes).items() <= by_keys.pop(likes).items()
        assert by_hand == by_keys
        assert not any(c.zeb.id in rows.values() for rows in by_hand.values())
        _clean(session)


def _one_after_the_other(PG, monkeypatch, first, second):
    """The answers to two calls, where `second` arrives while `first` holds a
    group's lock and has to wait for it."""
    held, once = threading.Event(), threading.Lock()
    # A route takes one, and an erasure all of the account's together.
    locks = {name: getattr(main, name) for name in ("_lock_group",
                                                    "_lock_groups")}

    def watched(lock):
        def locked(session, which):
            group = lock(session, which)
            if once.acquire(blocking=False):
                pid = session.connection().exec_driver_sql(
                    "SELECT pg_backend_pid()").scalar()
                held.set()
                _until_blocking(PG, pid)
            return group
        return locked

    for name, lock in locks.items():
        monkeypatch.setattr(main, name, watched(lock))
    try:
        with ThreadPoolExecutor(2) as pool:
            one = pool.submit(first)
            assert held.wait(30), one
            two = pool.submit(second)
            return one.result(60), two.result(60)
    finally:
        for name, lock in locks.items():
            monkeypatch.setattr(main, name, lock)


@pg_only
@pytest.mark.parametrize("first", ["erase", "other"])
@pytest.mark.parametrize("about", ["message", "name"])
def test_erase_racing_a_report_about_them_leaves_no_report(
        PG, monkeypatch, about, first):
    """Filed a moment too late, it would keep their address and their words for
    good: nothing looks for an erased account again."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as session:
        zeb = _numbered(session)
        asha = _friend(session, zeb, "Asha")
        group = _made_by(session, zeb, asha)
        said = _sent(_talk(zeb, group))["id"]
        _ask_deletion(zeb)
        was = session.query(func.max(main.SafetyEvidence.id)).scalar() or 0

        def erase():
            with PG() as mine:
                return _erase(mine, zeb)

        def report():
            return (_report(asha, group, said) if about == "message"
                    else _report_group(asha, group))

        if first == "erase":
            counts, answer = _one_after_the_other(PG, monkeypatch, erase, report)
        else:
            answer, counts = _one_after_the_other(PG, monkeypatch, report, erase)
        assert counts["users"] == 1
        # The name is still the group's, and by then nobody's in particular.
        late = first == "erase"
        assert answer.status_code == (
            404 if late and about == "message" else 200), answer.text
        session.rollback()
        assert session.query(main.SafetyReport).filter_by(
            reported_email=zeb.email).count() == 0
        assert session.query(main.SafetyEvidence).filter(
            main.SafetyEvidence.id > was).count() == (
                1 if late and about == "name" else 0)


def test_erase_costs_the_same_for_two_groups_and_for_twenty(db):
    """The coins of everybody wait until it is done."""
    def queries(groups):
        zeb, asha = _numbered(db), _person(db, "Asha")
        _match(db, zeb, asha)
        for _ in range(groups):
            main._RATE_STORES.clear()
            group = _group_of(db, asha, zeb)
            db.add(main.ConnectGroupMessage(
                group_id=group.id, kind="text", sender_id=zeb.id,
                text="c2VhbGVk", encrypted=True, key_version=1,
                created_at=main._now_str()))
        db.commit()
        return _queries(db, lambda: main._erase_from_groups(db, zeb.id))

    assert queries(2) == queries(20)


def test_erase_costs_the_same_for_two_kept_chats_and_for_twenty(db):
    """Groups that everybody left, which somebody else kept too."""
    def queries(groups):
        zeb, asha = _numbered(db), _person(db, "Asha")
        for _ in range(groups):
            group = _group_of(db, asha, zeb)
            db.query(main.ConnectGroupMember).filter_by(
                group_id=group.id).update({"status": "left", "last_message_id": 1})
            db.query(main.ConnectGroup).filter_by(id=group.id).update(
                {"emptied_at": main._now_str()})
        db.commit()
        return _queries(db, lambda: main._erase_from_groups(db, zeb.id))

    assert queries(2) == queries(20)


@pg_only
@pytest.mark.parametrize("first", ["erase", "other"])
@pytest.mark.parametrize("other", ["remove", "leave", "send", "last to leave"])
def test_erase_racing_what_others_do_in_the_group(PG, monkeypatch, other,
                                                  first):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as session:
        zeb = _numbered(session)
        asha = _friend(session, zeb, "Asha")
        more = [] if other == "last to leave" else [_friend(session, zeb)]
        group = _made_by(session, zeb, asha, *more)
        words = _sent(_talk(zeb, group))["text"]
        _sent(_talk(asha, group))
        _ask_deletion(zeb)                       # and Asha is an admin
        _keys(asha, group)

        def erase():
            with PG() as mine:
                return _erase(mine, zeb)

        does = {"remove": lambda: _remove(asha, group, zeb),
                "leave": lambda: _leave(asha, group),
                "last to leave": lambda: _leave(asha, group),
                "send": lambda: _talk(asha, group)}[other]
        if first == "erase":
            counts, answer = _one_after_the_other(PG, monkeypatch, erase, does)
        else:
            answer, counts = _one_after_the_other(PG, monkeypatch, does, erase)
        assert counts["users"] == 1
        # Somebody erased is nobody to remove.
        assert answer.status_code == (
            404 if (other, first) == ("remove", "erase") else 200), answer.text
        assert _traces(session, zeb.id, words) == []
        there = session.query(main.ConnectGroup).filter_by(id=group.id).count()
        assert there == 1
        if other == "last to leave":
            assert _page(asha, group)["messages"][-1]["text"] == "left"
            assert session.query(main.ConnectGroup.emptied_at).filter_by(
                id=group.id).scalar()
        else:
            assert _admins(session, group) == {
                more[0].id if other == "leave" else asha.id}


@pg_only
def test_erase_of_two_people_at_once_in_the_same_groups(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as session:
        zeb = _numbered(session)
        yan = _numbered(session, "Yan")
        _match(session, zeb, yan)
        groups = [_made_by(session, zeb, yan), _made_by(session, yan, zeb)]
        for group in groups:
            for person in (zeb, yan):
                said = _sent(_talk(person, group))["id"]
                assert _like(yan, group, said).status_code == 200
        for person in (zeb, yan):
            _ask_deletion(person)
        meet = threading.Barrier(2)

        def erase(person):
            with PG() as mine:
                meet.wait(10)
                return _erase(mine, person)

        with ThreadPoolExecutor(2) as pool:
            done = [f.result(60) for f in
                    [pool.submit(erase, p) for p in (zeb, yan)]]
        assert sum(d.get("connect_groups", 0) for d in done) == 2
        assert _traces(session, zeb.id) == _traces(session, yan.id) == []
        session.rollback()
        assert session.query(main.ConnectGroup).filter(
            main.ConnectGroup.id.in_([g.id for g in groups])).count() == 0


@pg_only
def test_delete_of_both_admins_at_once_still_leaves_one_in_charge(
        PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as session:
        asha = _person(session)
        ben, cy = _friend(session, asha), _friend(session, asha, "Cy")
        group = _made_by(session, asha, ben, cy)
        assert _set_role(asha, group, ben, "admin").status_code == 200
        main._get_vault(session)
        meet = threading.Barrier(2)

        def delete(person):
            meet.wait(10)
            _ask_deletion(person)

        with ThreadPoolExecutor(2) as pool:
            for done in [pool.submit(delete, p) for p in (asha, ben)]:
                done.result(60)
        assert _admins(session, group) == {asha.id, ben.id, cy.id}
        assert _version(session, group) == 3
        _clean(session)
