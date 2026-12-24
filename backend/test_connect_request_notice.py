"""Telling somebody that they were liked, and never by whom.

What it has to hold: one open bell row and one push in six hours for each
person, whoever likes them and however many at once; nobody is told of a like
that "Liked you" would not show them; and whoever sent the like cannot tell from
the answer whether anybody was told.

The people and requests are made with the helpers of test_groups_api.py.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import json
import os
import re
import sys
import threading
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_connect_request_notice.db")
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
from sqlalchemy import create_engine, event, inspect, or_, text  # noqa: E402
# Fixtures among them: pytest finds those by name in this module.
from test_groups_api import (  # noqa: E402,F401
    PG, _block, _headers, _idle_maintenance, _person, _pg_factory, _queries,
    _restrict, client, db, pg_only)
from test_groups_notify import (  # noqa: E402,F401
    _bells, _look_at_the_bell, _of, told)

KIND = "connection_request"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _no_swipes_left():
    """`db` clears away the people; these are this file's own."""
    yield
    with main.SessionLocal() as session:
        session.query(main.SwipeAction).filter(or_(
            main.SwipeAction.swiper_email.like("%@groups.test"),
            main.SwipeAction.target_email.like("%@groups.test"))).delete()
        session.commit()


# ── Helpers ──────────────────────────────────────────────────────────────────

def _swipe(who, whom, action="like"):
    return client.post("/api/connect/swipe", headers=_headers(who), json={
        "swiper_email": who.email, "target_id": whom.handle, "action": action})


def _undo(who, whom):
    return client.post("/api/connect/swipe/undo", headers=_headers(who), json={
        "swiper_email": who.email, "target_id": whom.handle})


def _card(db, person, **columns):
    db.query(main.ConnectProfile).filter_by(user_email=person.email).update(columns)
    db.commit()


def _account(db, person, **columns):
    db.query(main.User).filter_by(id=person.id).update(columns)
    db.commit()


def _card_id(db, person):
    return db.query(main.ConnectProfile.id).filter_by(
        user_email=person.email).scalar()


def _liked(db, who, whom, action="like"):
    """The row a like leaves, without the route and so without a notice."""
    db.add(main.SwipeAction(swiper_email=who.email, target_email=whom.email,
                            action=action, source="deck",
                            created_at=main._now_str()))
    db.commit()


def _liked_you(person):
    """The handles that "Liked you" shows this person."""
    answer = client.get(f"/api/connect/likes/{person.email}",
                        headers=_headers(person))
    assert answer.status_code == 200, answer.text
    return [p["id"] for p in answer.json()["profiles"]]


def _pushed_ago(db, person, **ago):
    at = datetime.now() - timedelta(**ago)
    _card(db, person, request_pushed_at=at.strftime("%Y-%m-%d %H:%M:%S"))


def _nothing(db, told, person):
    return not told.pushes and not told.live and not _bells(db, person)


# ── What is said ─────────────────────────────────────────────────────────────

def test_a_like_tells_whoever_was_liked_and_not_by_whom(db, told, caplog):
    asha, ben, cy = _person(db, "Ashalata"), _person(db, "Benedikt"), _person(db)
    for liker, action in ((ben, "like"), (cy, "star")):
        _card(db, asha, request_pushed_at=None)
        db.query(main.ConnectNotification).delete()
        db.commit()
        told.clear()
        answer = _swipe(liker, asha, action)
        assert answer.status_code == 200, answer.text
        # All of it, and the same for both: no name, handle, number or star.
        assert told.pushes == [([asha.email], KIND, {})]
        (row,) = _bells(db, asha)
        assert (row.type, row.seen, bool(row.pinned)) == ("admin", False, False)
        assert json.loads(row.payload) == {
            "title": "New connection request",
            "body": "Someone would like to connect with you.",
            "kind": KIND}
        assert _bells(db, liker) == []
        # The app's bell asks by itself every half a minute, so nothing is sent
        # to open apps (home_page.dart).
        assert told.live == []
    logged = caplog.text
    for person in (asha, ben, cy):
        for secret in (person.email, person.handle, person.email.split("@")[0]):
            assert secret not in logged


def test_the_push_an_installed_phone_gets_names_nobody(db, monkeypatch):
    asha, ben = _person(db, "Ashalata"), _person(db, "Benedikt")
    db.add(main.PushDevice(user_email=asha.email, token="ashas-phone",
                           platform="android", created_at=main._now_str(),
                           last_seen_at=main._now_str()))
    db.commit()
    bodies = []

    class Now:
        def submit(self, call, *args):
            call(*args)

    monkeypatch.setattr(main, "_PUSH_POOL", Now())
    monkeypatch.setattr(main, "_PUSH_SENDER", (
        "goyo", lambda url, body: (bodies.append(body), (200, {}))[1]))
    try:
        assert _swipe(ben, asha).status_code == 200
    finally:
        db.query(main.PushDevice).filter_by(token="ashas-phone").delete()
        db.commit()
    (body,) = bodies
    assert body["message"]["token"] == "ashas-phone"
    assert body["message"]["data"] == {"type": "intro", "kind": KIND}
    assert body["message"]["notification"]["title"] == "New connection request"
    wire = json.dumps(body)
    for secret in ("Benedikt", ben.email, ben.handle, ben.photo, asha.email):
        assert secret not in wire


def test_the_bell_is_kept_under_the_address_as_the_account_spells_it(db, told):
    asha, ben = _person(db), _person(db)
    asha.email = asha.email.replace("@groups", "@Groups").capitalize()
    asha.email = asha.email[0].upper() + "X" + asha.email[1:]
    _account(db, asha, email=asha.email)
    db.query(main.ConnectProfile).filter_by(public_id=asha.handle).update(
        {"user_email": asha.email.lower(), "user_id": None})
    db.commit()
    assert _swipe(ben, asha).status_code == 200
    seen = client.get(f"/api/connect/notifications/{asha.email}",
                      headers=_headers(asha)).json()["notifications"]
    assert [n["payload"]["kind"] for n in seen] == [KIND]


# ── How often ────────────────────────────────────────────────────────────────

def test_one_open_row_and_one_push_however_many_like_them(db, told):
    asha, others = _person(db), [_person(db) for _ in range(3)]
    assert _swipe(others[0], asha).status_code == 200
    (first,) = _bells(db, asha)
    db.query(main.ConnectNotification).filter_by(id=first.id).update(
        {"created_at": "2026-01-01 00:00:00"})
    db.commit()
    for person in others[1:]:
        assert _swipe(person, asha).status_code == 200
    (row,) = _bells(db, asha)
    assert row.id == first.id and row.created_at > "2026-01-01 00:00:00"
    assert told.pushed(KIND) == _of(asha)
    # Read, and another like: a new row, and still no push.
    _look_at_the_bell(asha)
    assert _swipe(_person(db), asha).status_code == 200
    assert [r.seen for r in _bells(db, asha)] == [True, False]
    assert told.pushed(KIND) == _of(asha)


def test_the_next_push_is_six_hours_after_the_last(db, told):
    asha = _person(db)
    for ago, due in ((dict(hours=5, minutes=59), False), (dict(hours=6), True)):
        told.clear()
        _pushed_ago(db, asha, **ago)
        assert _swipe(_person(db), asha).status_code == 200
        assert told.pushed(KIND) == (_of(asha) if due else [])
        assert len(_bells(db, asha)) == 1
    # The one that was sent starts the six hours again.
    assert _swipe(_person(db), asha).status_code == 200
    assert told.pushed(KIND) == _of(asha)


def test_a_like_that_sends_no_push_does_not_put_the_next_one_off(db, told):
    asha = _person(db)
    _pushed_ago(db, asha, hours=5)
    before = db.query(main.ConnectProfile.request_pushed_at).filter_by(
        user_email=asha.email).scalar()
    assert _swipe(_person(db), asha).status_code == 200
    db.rollback()
    assert db.query(main.ConnectProfile.request_pushed_at).filter_by(
        user_email=asha.email).scalar() == before


def test_clearing_the_bell_does_not_bring_another_push(db, told):
    asha = _person(db)
    assert _swipe(_person(db), asha).status_code == 200
    assert client.delete(f"/api/connect/notifications/{asha.email}",
                         headers=_headers(asha)).status_code == 200
    assert _swipe(_person(db), asha).status_code == 200
    assert len(_bells(db, asha)) == 1
    assert told.pushed(KIND) == _of(asha)


def test_somebody_who_turned_the_bell_off_gets_the_push_alone(db, told):
    asha = _person(db, notif_in_app=False)
    for _ in range(2):
        assert _swipe(_person(db), asha).status_code == 200
    assert _bells(db, asha) == []
    assert told.pushed(KIND) == _of(asha)


def test_taking_a_like_back_and_liking_again_adds_nothing(db, told):
    asha, ben = _person(db), _person(db)
    for _ in range(4):
        assert _swipe(ben, asha).status_code == 200
        assert _swipe(ben, asha, "pass").status_code == 200
        assert _undo(ben, asha).json() == {"restored": True}
    assert len(_bells(db, asha)) == 1
    assert told.pushed(KIND) == _of(asha)


# ── Which likes ──────────────────────────────────────────────────────────────

def test_a_pass_tells_nobody(db, told):
    asha, ben = _person(db), _person(db)
    assert _swipe(ben, asha, "pass").status_code == 200
    assert _nothing(db, told, asha)


@pytest.mark.parametrize("first", ["like", "star"])
@pytest.mark.parametrize("again", ["like", "star"])
def test_a_like_sent_again_tells_nobody(db, told, first, again):
    asha, ben = _person(db), _person(db)
    _liked(db, ben, asha, first)
    assert _swipe(ben, asha, again).status_code == 200
    assert _nothing(db, told, asha)
    db.rollback()
    assert db.query(main.SwipeAction.action).filter_by(
        swiper_email=ben.email).scalar() == again


@pytest.mark.parametrize("action", ["like", "star"])
def test_a_pass_that_becomes_a_like_is_a_new_like(db, told, action):
    asha, ben = _person(db), _person(db)
    _liked(db, ben, asha, "pass")
    assert _swipe(ben, asha, action).status_code == 200
    assert told.pushed(KIND) == _of(asha)


def test_a_like_that_makes_a_match_sends_only_the_match(db, told):
    asha, ben = _person(db), _person(db)
    _liked(db, asha, ben)
    assert _swipe(ben, asha).json()["matched"] is True
    assert [k for _, k, _ in told.pushes] == ["match"]
    for person in (asha, ben):
        assert [r.type for r in _bells(db, person)] == ["match"]


# ── Whose likes: what "Liked you" shows, and nothing else ────────────────────

def _hidden(db, asha, ben):
    _card(db, ben, discoverable=False)


def _shadowbanned(db, asha, ben):
    _card(db, ben, shadowbanned=True)


def _passed_on(db, asha, ben):
    _liked(db, asha, ben, "pass")


def _liked_back_while_shadowbanned(db, asha, ben):
    _card(db, asha, shadowbanned=True)         # else it would be a match
    _liked(db, asha, ben)


def _blocks(db, asha, ben):
    _block(db, asha, ben)


def _is_blocked_by(db, asha, ben):
    _block(db, ben, asha)


def _restricted(db, asha, ben):
    _restrict(db, ben)


def _nothing_wrong(db, asha, ben):
    pass


_LIKERS = {_nothing_wrong: True, _hidden: False, _shadowbanned: False,
           _passed_on: False, _liked_back_while_shadowbanned: False,
           _blocks: False, _is_blocked_by: False, _restricted: False}


@pytest.mark.parametrize("what", _LIKERS)
def test_a_notice_is_sent_only_for_a_like_that_liked_you_shows(db, told, what):
    """The helper by itself, since the route refuses some of these: what is
    asked is whether the like is one to tell of now, after the route."""
    asha, ben = _person(db), _person(db)
    _liked(db, ben, asha)
    # Somebody else, whose like shows whatever becomes of Ben's.
    _liked(db, _person(db), asha)
    what(db, asha, ben)
    main._connect_notify_request(_card_id(db, asha), ben.email)
    shown = ben.handle in _liked_you(asha)
    assert shown == _LIKERS[what]
    assert bool(told.pushes) == bool(_bells(db, asha)) == shown


def test_a_like_taken_back_before_anybody_was_told_is_not_told(db, told):
    asha, ben = _person(db), _person(db)
    _liked(db, ben, asha, "pass")
    main._connect_notify_request(_card_id(db, asha), ben.email)
    main._connect_notify_request(_card_id(db, asha), _person(db).email)
    assert _nothing(db, told, asha)


# ── Who is told ──────────────────────────────────────────────────────────────

@pytest.mark.parametrize("account, card", [
    (dict(status="Suspended"), {}), (dict(status="Deleted"), {}),
    (dict(dob=f"{datetime.now().year - 16}-01-01"), {}),
    ({}, dict(discoverable=False)), ("restricted", {})])
def test_somebody_who_cannot_be_reached_is_not_told(db, told, account, card):
    asha, ben = _person(db), _person(db)
    _liked(db, ben, asha)
    if account == "restricted":
        _restrict(db, asha)
    elif account:
        _account(db, asha, **account)
    if card:
        _card(db, asha, **card)
    main._connect_notify_request(_card_id(db, asha), ben.email)
    assert _nothing(db, told, asha)
    main._connect_notify_request(-1, ben.email)          # an erased card
    assert told.pushes == []


def test_a_shadowbanned_person_is_told_like_anybody_else(db, told):
    """"Liked you" shows them the like, and its absence here would tell them."""
    asha, ben = _person(db), _person(db)
    _card(db, asha, shadowbanned=True)
    assert _swipe(ben, asha).status_code == 200
    assert _liked_you(asha) == [ben.handle]
    assert told.pushed(KIND) == _of(asha)


def test_an_address_that_changes_hands_meanwhile_is_not_written_to(
        db, told, monkeypatch, caplog):
    """Else the row would stay behind at an address its account has left."""
    asha, ben = _person(db), _person(db)
    _liked(db, ben, asha)
    lock, moved = main._lock_address, []

    def moved_while_waiting(session, address, shared):
        if not moved:
            moved.append(True)
            with main.SessionLocal() as other:
                _account(other, asha, email=f"new-{asha.email}")
        lock(session, address, shared)

    monkeypatch.setattr(main, "_lock_address", moved_while_waiting)
    main._connect_notify_request(_card_id(db, asha), ben.email)
    assert _nothing(db, told, asha)
    assert "_connect_notify_request: AddressInMotion" in caplog.text


# ── What whoever liked can tell ──────────────────────────────────────────────

def test_a_like_answered_just_before_the_notice_is_not_told(db, told,
                                                            monkeypatch):
    """The wait for their address can be a wait for that very answer."""
    asha, ben = _person(db), _person(db)
    hold, answered = main._hold_account_address, []

    def answer_first(*args):
        if not answered:
            answered.append(True)
            with main.SessionLocal() as other:
                _liked(other, asha, ben, "pass")
        return hold(*args)

    monkeypatch.setattr(main, "_hold_account_address", answer_first)
    assert _swipe(ben, asha).status_code == 200
    assert answered and _nothing(db, told, asha)


@pytest.mark.parametrize("spelled", [str, str.capitalize])
def test_two_who_are_connected_already_ask_for_nothing(db, told, spelled):
    """Nearby connects two people with no like from either, and search still
    offers them to each other. The answer is the usual one."""
    asha, ben = _person(db), _person(db)
    match = main.ConnectMatch(user_a=spelled(asha.email), user_b=ben.email,
                              created_at=main._now_str())
    db.add(match)
    db.commit()
    try:
        answer = _swipe(ben, asha)
        assert (answer.status_code, answer.json()["matched"]) == (200, False)
        assert _nothing(db, told, asha)
    finally:
        db.query(main.ConnectMatch).filter_by(id=match.id).delete()
        db.commit()


def test_a_clock_that_was_ahead_does_not_silence_the_push(db, told):
    asha, ben = _person(db), _person(db)
    _pushed_ago(db, asha, days=-400)
    assert _swipe(ben, asha).status_code == 200
    assert told.pushed(KIND) == _of(asha)
    db.expire_all()
    pushed = db.query(main.ConnectProfile.request_pushed_at).filter_by(
        user_email=asha.email).scalar()
    assert pushed <= main._now_str()


def test_a_card_with_capitals_is_not_told_of_what_liked_you_hides(db, told):
    """An old account's. "Liked you" does not open for it, so there would be
    nothing to see."""
    asha, ben = _person(db), _person(db)
    _card(db, asha, user_email=asha.email.replace("groups", "Groups"))
    assert _swipe(ben, asha).status_code == 200
    assert not told.pushes
    assert db.query(main.ConnectNotification).count() == 0


def test_the_bell_is_written_before_the_card_as_an_erasure_does(db, told):
    asha, ben = _person(db), _person(db)
    written = []

    def note(conn, cursor, statement, *rest):
        words = statement.split()
        if words[0] == "UPDATE":
            written.append(words[1])

    event.listen(main.engine, "before_cursor_execute", note)
    try:
        assert _swipe(ben, asha).status_code == 200
    finally:
        event.remove(main.engine, "before_cursor_execute", note)
    assert written == ["connect_notifications", "connect_profiles"]


def test_the_answer_is_the_same_whether_or_not_anybody_was_told(
        db, told, monkeypatch):
    """The same words, the same queries, and the same thing left to do after."""
    waiting = []

    class Later:
        def submit(self, call, *args):
            waiting.append(lambda: call(*args))

    monkeypatch.setattr(main, "_GROUP_NOTICE_POOLS", [Later()])
    seen = []
    for what in (_nothing_wrong, _hidden, _shadowbanned, _passed_on,
                 _liked_back_while_shadowbanned):
        asha, ben = _person(db), _person(db)
        what(db, asha, ben)
        waiting.clear()
        answers = []
        main._TOKEN_VERSIONS.clear()
        queries = _queries(db, lambda: answers.append(_swipe(ben, asha)))
        (answer,) = answers
        seen.append((answer.status_code, answer.json(), queries, len(waiting)))
        assert _nothing(db, told, asha)          # not before it has answered
        waiting[0]()
        assert bool(told.pushes) == _LIKERS[what]
        told.clear()
    status, body, _, _ = seen[0]
    assert status == 200 and sorted(body) == ["budget", "matched"]
    assert all(s == seen[0] for s in seen[:4])
    # Theirs asks whether each of the two is shadowbanned, as it always has.
    assert (seen[4][0], seen[4][1], seen[4][3]) == (status, body, 1)


def _breaks_at_the_push(monkeypatch):
    def broken(session, emails, *args):
        raise RuntimeError(emails[0])
    monkeypatch.setattr(main, "_push_to_devices", broken)


def _breaks_in_the_database(monkeypatch):
    monkeypatch.setattr(main, "_waiting_likes", lambda session, *a: (
        session.execute(text("SELECT 1 FROM nowhere WHERE x = :a"),
                        {"a": a[0]})))


@pytest.mark.parametrize("breaks", [_breaks_at_the_push,
                                    _breaks_in_the_database])
def test_failure_to_tell_costs_the_liker_nothing(
        db, told, monkeypatch, caplog, breaks):
    asha, ben, cy = _person(db), _person(db), _person(db)
    fine = _swipe(cy, asha)
    _card(db, asha, request_pushed_at=None)
    breaks(monkeypatch)
    answer = _swipe(ben, asha)
    assert (answer.status_code, answer.json()) == (200, fine.json())
    noted = [r.getMessage() for r in caplog.records
             if "_connect_notify_request" in r.getMessage()]
    assert len(noted) == 1
    assert "@" not in noted[0]


# ── An account that goes ─────────────────────────────────────────────────────

def test_the_notice_goes_with_its_owner_and_outlives_whoever_liked(db, told):
    asha, ben = _person(db), _person(db)
    assert _swipe(ben, asha).status_code == 200
    main.purge_personal_data(db, ben.email, ben.id)
    db.commit()
    (row,) = _bells(db, asha)                   # it never said who
    assert ben.name not in row.payload
    main.purge_personal_data(db, asha.email, asha.id)
    db.commit()
    assert _bells(db, asha) == []


# ── The column, on a database from before it ─────────────────────────────────

def _gets_the_column(engine):
    def columns():
        return {c["name"] for c in
                inspect(engine).get_columns("connect_profiles")}

    with engine.begin() as conn:
        conn.execute(text(
            "ALTER TABLE connect_profiles DROP COLUMN request_pushed_at"))
    assert "request_pushed_at" not in columns()
    for _start in range(2):
        with engine.connect() as conn:
            main._apply_additive_columns(
                conn, engine.dialect.name == "sqlite",
                [c for c in main._LATE_ADDITIVE_COLUMNS
                 if c[0] == "connect_profiles"])
        assert "request_pushed_at" in columns()


def test_an_older_database_gets_the_column(tmp_path):
    engine = create_engine(f"sqlite:///{(tmp_path / 'old.db').as_posix()}")
    main.Base.metadata.create_all(engine)
    _gets_the_column(engine)
    engine.dispose()


def test_an_installed_app_does_nothing_new_with_the_notice():
    """It opens the Chats list for the push (test_push.py), shows the row as a
    notice that leads nowhere, and never heard of a live event of this name."""
    lib = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..",
                       "flutter_app", "lib")
    with open(os.path.join(lib, "services", "app_routing.dart"),
              encoding="utf-8") as source:
        case = source.read().split("case 'admin':")[1].split("default:")[0]
    code = re.sub(r"//.*", "", case)
    assert "kind?.toString() == 'support_message'" in code
    assert code.rstrip().endswith("return NotificationTarget.stay;")


# ── Two at once ──────────────────────────────────────────────────────────────

def _six_at_once(db, told, monkeypatch):
    """As from several servers: nothing in memory keeps the notices apart."""
    asha, others = _person(db), [_person(db) for _ in range(6)]
    for person in others:
        _liked(db, person, asha)
    card = _card_id(db, asha)
    db.commit()
    gate, lock = threading.Barrier(6), main._one_notice_at_a_time

    def together(session, card_id):
        gate.wait(30)
        lock(session, card_id)

    monkeypatch.setattr(main, "_one_notice_at_a_time", together)
    for _ in range(3):
        db.query(main.ConnectNotification).filter_by(
            user_email=asha.email).delete()
        db.commit()
        for ago, pushes in ((7, 1), (5, 0)):
            _pushed_ago(db, asha, hours=ago)
            told.clear()
            with ThreadPoolExecutor(6) as pool:
                for done in [pool.submit(main._connect_notify_request, card,
                                         p.email) for p in others]:
                    done.result(60)
            assert len(told.pushed(KIND)) == pushes
            assert len(_bells(db, asha)) == 1


def test_likes_at_the_same_moment_leave_one_row_and_one_push(
        db, told, monkeypatch, caplog):
    _six_at_once(db, told, monkeypatch)
    assert "_connect_notify_request" not in caplog.text


@pg_only
def test_likes_at_the_same_moment_on_postgres(PG, told, monkeypatch, caplog):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        _six_at_once(db, told, monkeypatch)
    assert "_connect_notify_request" not in caplog.text


@pg_only
def test_telling_is_the_same_on_postgres(PG, told, monkeypatch, caplog):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        for same in (test_one_open_row_and_one_push_however_many_like_them,
                     test_the_next_push_is_six_hours_after_the_last,
                     test_clearing_the_bell_does_not_bring_another_push,
                     test_somebody_who_turned_the_bell_off_gets_the_push_alone,
                     test_taking_a_like_back_and_liking_again_adds_nothing,
                     test_the_notice_goes_with_its_owner_and_outlives_whoever_liked):
            told.clear()
            same(db, told)
            main._RATE_STORES.clear()
        for what in _LIKERS:
            told.clear()
            test_a_notice_is_sent_only_for_a_like_that_liked_you_shows(
                db, told, what)
        for breaks in (_breaks_at_the_push, _breaks_in_the_database):
            caplog.clear()
            with monkeypatch.context() as broken:
                test_failure_to_tell_costs_the_liker_nothing(
                    db, told, broken, caplog, breaks)
        db.rollback()
        _gets_the_column(PG.kw["bind"])


@pg_only
def test_a_notice_makes_nobody_wait_who_writes_about_them(
        PG, told, monkeypatch):
    """The next request of whoever liked them would take longer when somebody
    is told: from that a shadowbanned person could tell that nobody is. And one
    slow writer would have held up every like."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    bell, free = main._group_bell, []

    def look(session, kind, ref, people):
        bell(session, kind, ref, people)
        with PG() as other:
            free.append(other.execute(text(
                "SELECT pg_try_advisory_xact_lock_shared(:n, hashtext(:a))"),
                {"n": main._ADDRESS_LOCK_NS, "a": people[0].email}).scalar())

    monkeypatch.setattr(main, "_group_bell", look)
    with PG() as db:
        asha, ben = _person(db), _person(db)
        assert _swipe(ben, asha).status_code == 200
        assert free == [True] and told.pushed(KIND) == _of(asha)


@pg_only
def test_phones_are_told_after_the_commit_with_nothing_held(
        PG, told, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    pool, moments = PG.kw["bind"].pool, []

    def look(session, emails, kind, payload):
        assert not session.in_transaction()
        with PG() as other:
            card = other.query(main.ConnectProfile).filter_by(
                user_email=emails[0]).with_for_update(nowait=True).one()
            assert card.request_pushed_at
            assert other.query(main.ConnectNotification).filter_by(
                user_email=emails[0]).count() == 1
            assert other.execute(text(
                "SELECT pg_try_advisory_xact_lock(:n, hashtext(:a))"),
                {"n": main._ADDRESS_LOCK_NS, "a": emails[0]}).scalar()
        moments.append(pool.checkedout())
        told.to_devices(session, emails, kind, payload)

    monkeypatch.setattr(main, "_push_to_devices", look)
    with PG() as db:
        asha, ben = _person(db), _person(db)
        _liked(db, ben, asha)
        card = _card_id(db, asha)
        db.commit()
        main._connect_notify_request(card, ben.email)
    assert told.pushed(KIND) == _of(asha)
    assert moments == [0]
