"""Group chats over the API: who may see one, and what each person may do in it.

The first section is the gate every group route goes through (_group_for). What
it has to hold: somebody outside a group cannot tell it from a group that never
existed, whatever the reason they are outside, and a decision taken under the
group's lock never rests on a membership read before it.

Then one section for each thing people do, over real requests.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import collections
import contextlib
import json
import os
import random
import sys
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from types import SimpleNamespace

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_groups_api.db")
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
from social import groups as social_groups  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from sqlalchemy import create_engine, event, func, text  # noqa: E402
from sqlalchemy.orm import sessionmaker  # noqa: E402

_PG = os.getenv("GOYO_TEST_POSTGRES_URL")
pg_only = pytest.mark.skipif(
    not _PG, reason="needs a throwaway Postgres in GOYO_TEST_POSTGRES_URL")

BORN = "1990-04-17"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── Making people, matches and groups ────────────────────────────────────────
# Every helper takes the session, so it serves both databases, commits, and
# hands back plain values that outlive it.

def _person(db, name="Asha", *, card=True, **account):
    """An account with a Connect card. `account` overrides columns of users;
    card=False makes somebody who never opened Connect."""
    email = f"{uuid.uuid4().hex}@groups.test"
    user = main.User(**{**dict(
        user_name=email.split("@")[0], email=email, password="x", role="User",
        status="Active", joined="2026-01-01", first_name=name,
        last_name="Surname", dob=BORN,
        profile_image_url=f"/uploads/{uuid.uuid4().hex}.jpg"), **account})
    db.add(user)
    db.flush()
    person = SimpleNamespace(id=user.id, email=email, name=name,
                             photo=user.profile_image_url, handle=None)
    if card:
        person.handle = uuid.uuid4().hex
        db.add(main.ConnectProfile(
            user_id=user.id, user_email=email, display_name=name, age=36,
            dob=BORN, gender="other", public_id=person.handle,
            created_at=main._now_str()))
    db.commit()
    return person


def _match(db, a, b):
    """Connect the two; returns the match id."""
    low, high = sorted([a.email, b.email])
    match = main.ConnectMatch(user_a=low, user_b=high,
                              created_at=main._now_str())
    db.add(match)
    db.commit()
    return match.id


def _join(db, group, person, status="active", role="member"):
    """Give `person` a membership of `group`, whatever its status."""
    db.add(main.ConnectGroupMember(
        group_id=group.id, user_id=person.id, role=role, status=status,
        joined_at=main._now_str() if status == "active" else None))
    db.commit()


def _group(db, admin, *members, **columns):
    """A group made by `admin`, with `members` already in it."""
    row = main.ConnectGroup(**{**dict(
        ref=uuid.uuid4().hex, client_id=uuid.uuid4().hex, name="Skye in May",
        created_by_id=admin.id, name_set_by_id=admin.id,
        created_at=main._now_str()), **columns})
    db.add(row)
    db.commit()
    group = SimpleNamespace(id=row.id, ref=row.ref)
    _join(db, group, admin, role="admin")
    for member in members:
        _join(db, group, member)
    return group


def _set_member(db, group, person, **columns):
    db.query(main.ConnectGroupMember).filter_by(
        group_id=group.id, user_id=person.id).update(columns)
    db.commit()


def _headers(person):
    """The Authorization header of this person's signed-in phone."""
    return {"authorization": f"Bearer {main.create_session_token(person.email)}"}


def _request(headers=None):
    """A Request stand-in for calling a helper without going through a route."""
    return SimpleNamespace(headers=headers or {}, client=None, url=None,
                           scope={"path": "/api/connect/groups"})


def _refusal(call):
    """(status, detail, headers) of the refusal `call()` ends in: all of it
    that reaches the phone."""
    with pytest.raises(main.HTTPException) as refused:
        call()
    return (refused.value.status_code, refused.value.detail,
            refused.value.headers)


def _queries(db, call):
    """How many statements `call()` sends on this session's database."""
    sent = []

    def note(conn, cursor, statement, *rest):
        sent.append(statement)

    event.listen(db.get_bind(), "before_cursor_execute", note)
    try:
        call()
    finally:
        event.remove(db.get_bind(), "before_cursor_execute", note)
    return len(sent)


def _clean_up(db):
    """Remove everything made for @groups.test people. By hand and in order:
    SQLite follows foreign keys only when asked, and the app does not ask."""
    db.rollback()
    people = db.query(main.User.id, main.User.email).filter(
        func.lower(main.User.email).like("%@groups.test")).all()
    ids, emails = [i for i, _ in people], [e.lower() for _, e in people]
    groups = [i for (i,) in db.query(main.ConnectGroup.id).filter(
        main.ConnectGroup.created_by_id.in_(ids))]
    messages = [i for (i,) in db.query(main.ConnectGroupMessage.id).filter(
        main.ConnectGroupMessage.group_id.in_(groups))]
    for column, values in (
            (main.ConnectGroupMessageLike.message_id, messages),
            (main.ConnectGroupMessage.group_id, groups),
            (main.ConnectGroupKey.group_id, groups),
            (main.ConnectGroupMember.group_id, groups),
            (main.ConnectGroup.id, groups),
            (main.ConnectGroupAction.user_id, ids),
            (main.ConnectMatch.user_a, emails),
            (main.ConnectBlock.blocker_email, emails),
            (main.ConnectNotification.user_email, emails),
            (main.ModerationAction.subject_email, emails),
            (main.SafetyReport.reporter_email, emails),
            (main.ConnectProfile.user_email, emails),
            (main.User.id, ids)):
        key = func.lower(column) if values is emails else column
        db.query(column.class_).filter(key.in_(values)).delete(
            synchronize_session=False)
    db.query(main.MediaDeletionJob).filter_by(reason="group_erased").delete()
    db.commit()
    main._TOKEN_VERSIONS.clear()


@pytest.fixture(autouse=True)
def _idle_maintenance(monkeypatch):
    """main starts its maintenance thread at import; within a minute it would
    sweep this database mid-test, and be counted by the tests of how many
    queries a request makes."""
    monkeypatch.setattr(main, "run_scheduled_maintenance", lambda *a, **k: {})
    monkeypatch.setattr(main, "run_media_deletion_sweep", lambda *a, **k: 0)


@pytest.fixture
def db():
    with main.SessionLocal() as session:
        yield session
        _clean_up(session)


@pytest.fixture(scope="module")
def _pg_factory():
    """Sessions on a Postgres schema of this file's own, dropped at the end."""
    schema = f"groups_api_{uuid.uuid4().hex[:8]}"
    admin = create_engine(_PG)
    with admin.begin() as conn:
        conn.execute(text(f"CREATE SCHEMA {schema}"))
    engine = create_engine(_PG, pool_size=20, max_overflow=10,
                           connect_args={"options": f"-csearch_path={schema}"})
    main.Base.metadata.create_all(engine)
    yield sessionmaker(bind=engine, autoflush=False)
    engine.dispose()
    with admin.begin() as conn:
        # A session a test left open would hold this up for ever: fail instead.
        conn.execute(text("SET LOCAL lock_timeout = '10s'"))
        conn.execute(text(f"DROP SCHEMA {schema} CASCADE"))
    admin.dispose()


@pytest.fixture
def PG(_pg_factory):
    """Makes Postgres sessions, for what only a real row lock can show."""
    yield _pg_factory
    with _pg_factory() as session:
        _clean_up(session)


# ── The gate: who may see a group ────────────────────────────────────────────

NOT_FOUND = (404, "Group not found", None)


def _made_up_answer(db, uid, **how):
    """What a ref nobody was ever given gets."""
    return _refusal(lambda: main._group_for(db, uid, uuid.uuid4().hex, **how))


def test_gate_lets_a_member_in(db):
    admin, member = _person(db), _person(db, "Ben")
    made = _group(db, admin, member)
    group, mine = main._group_for(db, member.id, made.ref)
    assert (group.id, mine.group_id, mine.user_id) == (
        made.id, made.id, member.id)


def test_gate_a_made_up_or_missing_ref_is_not_found(db):
    admin = _person(db)
    _group(db, admin)
    for ref in (uuid.uuid4().hex, None, "", "   "):
        for need in ("member", "admin", "invited", "joining"):
            for lock in (False, True):
                assert _refusal(lambda: main._group_for(
                    db, admin.id, ref, need=need, lock=lock)) == NOT_FOUND


def test_gate_an_outsider_cannot_tell_a_real_group_from_a_made_up_one(db):
    """Every way of being outside gets the made-up ref's answer, whatever was
    asked for: never a 403, which would say the group is there."""
    admin, stranger = _person(db), _person(db, "Sam")
    group = _group(db, admin)
    outside = [stranger]
    for status in ("declined", "cancelled", "left", "removed", "banished"):
        person = _person(db)
        # An admin once: the old role must open nothing either.
        _join(db, group, person, status=status, role="admin")
        outside.append(person)
    for person in outside:
        for need in ("member", "admin", "invited", "joining"):
            for lock in (False, True):
                how = {"need": need, "lock": lock}
                assert _refusal(lambda: main._group_for(
                    db, person.id, group.ref, **how)) == _made_up_answer(
                        db, person.id, **how) == NOT_FOUND


def test_gate_an_account_that_is_not_active_is_outside_its_own_groups(db):
    """Deleting an account leaves its membership as it was, so that restoring
    brings it back. Until then it must open nothing."""
    group = _group(db, _person(db))
    for account in ("Deleted", "Suspended"):
        for status, needs in (("active", ("member", "admin", "joining")),
                              ("invited", ("invited", "joining"))):
            person = _person(db, status=account)
            _join(db, group, person, status=status, role="admin")
            for need in needs:
                for lock in (False, True):
                    how = {"need": need, "lock": lock}
                    assert _refusal(lambda: main._group_for(
                        db, person.id, group.ref, **how)) == _made_up_answer(
                            db, person.id, **how) == NOT_FOUND


def test_gate_a_lock_sees_an_account_deleted_since(db):
    admin = _person(db)
    group = _group(db, admin)
    held = db.get(main.User, admin.id)
    main._group_for(db, admin.id, group.ref)
    with main.SessionLocal() as other:
        other.query(main.User).filter_by(id=admin.id).update(
            {"status": "Deleted"})
        other.commit()
    assert held.status == "Active"             # the stale copy, still in hand
    assert _refusal(lambda: main._group_for(
        db, admin.id, group.ref, lock=True)) == NOT_FOUND


def test_gate_a_closed_group_is_not_found_even_for_its_people(db):
    admin, invited = _person(db), _person(db, "Ben")
    group = _group(db, admin, closed_at=main._now_str())
    _join(db, group, invited, status="invited")
    for person, need in ((admin, "member"), (admin, "admin"),
                         (invited, "invited"), (invited, "joining"),
                         (admin, "joining")):
        assert _refusal(lambda: main._group_for(
            db, person.id, group.ref, need=need)) == NOT_FOUND


def test_gate_an_invitation_opens_only_the_invitation(db):
    admin, invited = _person(db), _person(db, "Ben")
    group = _group(db, admin)
    _join(db, group, invited, status="invited")
    _, mine = main._group_for(db, invited.id, group.ref, need="invited")
    assert mine.user_id == invited.id
    for need in ("member", "admin"):
        assert _refusal(lambda: main._group_for(
            db, invited.id, group.ref, need=need)) == NOT_FOUND
    # Somebody already in has no invitation left to answer.
    assert _refusal(lambda: main._group_for(
        db, admin.id, group.ref, need="invited")) == NOT_FOUND
    # Unless they are asking again, not knowing that they got in.
    for person in (invited, admin):
        assert main._group_for(db, person.id, group.ref,
                               need="joining")[1].user_id == person.id


def test_gate_only_an_admin_passes_for_admin(db):
    """A member may know the group is there, so they are told why instead."""
    admin, member, odd = _person(db), _person(db, "Ben"), _person(db, "Cy")
    group = _group(db, admin, member)
    _join(db, group, odd, role="owner")        # a role this version lacks
    assert main._group_for(
        db, admin.id, group.ref, need="admin")[1].user_id == admin.id
    for person in (member, odd):
        status, detail, _ = _refusal(lambda: main._group_for(
            db, person.id, group.ref, need="admin"))
        assert status == 403
        assert detail == "Only a group admin can do this."


def test_gate_an_unknown_need_is_a_mistake_in_the_code_not_a_way_in(db):
    admin = _person(db)
    group = _group(db, admin)
    for need in ("owner", "", None, "Admin"):
        for ref in (group.ref, "made-up"):
            with pytest.raises(KeyError):
                main._group_for(db, admin.id, ref, need=need)


def test_gate_a_lock_rereads_what_was_read_before_it(db):
    """The session still holds the row it read first. Without a fresh read the
    second answer would come from memory and let a removed person act."""
    admin, member = _person(db), _person(db, "Ben")
    group = _group(db, admin, member)
    held = main._group_for(db, member.id, group.ref)
    with main.SessionLocal() as other:
        _set_member(other, group, member, status="removed")
    assert held[1].status == "active"          # the stale copy, still in hand
    assert _refusal(lambda: main._group_for(
        db, member.id, group.ref, lock=True)) == NOT_FOUND


def test_gate_a_lock_sees_a_group_closed_since(db):
    admin = _person(db)
    group = _group(db, admin)
    held = main._group_for(db, admin.id, group.ref)
    with main.SessionLocal() as other:
        other.query(main.ConnectGroup).filter_by(id=group.id).update(
            {"closed_at": main._now_str()})
        other.commit()
    assert held[0].closed_at is None
    assert _refusal(lambda: main._group_for(
        db, admin.id, group.ref, lock=True)) == NOT_FOUND


def test_gate_locking_a_group_that_is_gone_gives_nothing(db):
    assert main._lock_group(db, -1) is None


def _is_removed(db, group, member):
    db.query(main.ConnectGroupMember).filter_by(
        group_id=group.id, user_id=member.id).update({"status": "removed"})


def _is_deleted(db, group, member):
    db.query(main.User).filter_by(id=member.id).update({"status": "Deleted"})


@pg_only
@pytest.mark.parametrize("change", [_is_removed, _is_deleted])
def test_gate_waits_for_the_lock_then_judges_afresh(PG, change):
    """The real race: a member acts while they are being removed, or their
    account deleted. Their request must wait, and then be refused by it."""
    with PG() as setup:
        admin, member = _person(setup), _person(setup, "Ben")
        group = _group(setup, admin, member)

    answers, ready = [], threading.Event()

    def act():
        with PG() as mine:
            held = main._group_for(mine, member.id, group.ref)
            pid = mine.execute(text("SELECT pg_backend_pid()")).scalar()
            answers.append((held[1].status, pid))
            ready.set()
            try:
                main._group_for(mine, member.id, group.ref, lock=True)
                answers.append("let in")
            except Exception as exc:  # noqa: BLE001
                answers.append((getattr(exc, "status_code", None),
                                getattr(exc, "detail", exc),
                                getattr(exc, "headers", None)))

    with PG() as changing, PG() as watching:
        main._lock_group(changing, group.id)
        change(changing, group, member)
        racer = threading.Thread(target=act)
        racer.start()
        assert ready.wait(30), answers
        waiting, deadline = False, time.time() + 30
        while not waiting and time.time() < deadline and racer.is_alive():
            waiting = watching.execute(text(
                "SELECT cardinality(pg_blocking_pids(:p)) > 0"),
                {"p": answers[0][1]}).scalar()
            time.sleep(0.02)
        assert waiting, f"nobody waited for the lock: {answers}"
        changing.commit()
        racer.join(30)
    assert not racer.is_alive(), "a request hung"
    assert answers[0][0] == "active"
    assert answers[1] == NOT_FOUND


@pg_only
def test_gate_answers_the_same_on_postgres(PG):
    """A zero byte is the one character Postgres refuses to compare, so a ref
    holding one would be an error where any other made-up ref is a 404."""
    with PG() as db:
        admin, stranger = _person(db), _person(db, "Sam")
        group = _group(db, admin)
        for lock in (False, True):
            assert main._group_for(db, admin.id, group.ref, need="admin",
                                   lock=lock)[0].id == group.id
            for ref in (group.ref, "made-up", "a\x00b", "\x00", None):
                assert _refusal(lambda: main._group_for(
                    db, stranger.id, ref, lock=lock)) == NOT_FOUND
        old = _with_old_card(db)
        assert {i: p["public_id"] for i, p in main._people(
            db, [admin.id, old.id]).items()} == {
                admin.id: admin.handle, old.id: old.handle}


# ── The gate: who is asking ──────────────────────────────────────────────────

def test_gate_caller_is_the_tokens_account(db):
    person = _person(db)
    assert main._group_caller(_request(_headers(person)), db) == (
        person.email, person.id)


def test_gate_caller_needs_a_session_a_card_and_to_be_an_adult(db):
    assert _refusal(lambda: main._group_caller(_request(), db))[0] == 401
    cardless = _person(db, card=False)
    assert _refusal(lambda: main._group_caller(
        _request(_headers(cardless)), db))[0] == 404
    teen = _person(db, dob=f"{time.localtime().tm_year - 15}-01-01")
    assert _refusal(lambda: main._group_caller(
        _request(_headers(teen)), db))[:2] == (403, main.CONNECT_ADULTS_ONLY)


# ── The gate: what is shown of people ────────────────────────────────────────

def test_gate_people_are_a_handle_a_first_name_and_a_photo(db):
    asha, ben = _person(db), _person(db, "Ben")
    people = main._people(db, [asha.id, ben.id, ben.id])
    assert people == {p.id: {"public_id": p.handle, "name": p.name,
                             "photo_url": p.photo} for p in (asha, ben)}
    shown = repr(people)
    assert "@" not in shown and BORN not in shown and "Surname" not in shown


def test_gate_people_leaves_out_who_is_not_live_or_has_no_card(db):
    active = _person(db)
    gone = [_person(db, status=s) for s in ("Deleted", "Suspended", "Pending")]
    cardless = _person(db, card=False)
    ids = [active.id, cardless.id, -1, None] + [p.id for p in gone]
    assert set(main._people(db, ids)) == {active.id}
    assert main._people(db, []) == {}


def test_gate_people_without_an_account_picture_show_their_connect_photo(db):
    """As the chat list does. Neither is no picture, not an empty address."""
    plain, bare = (_person(db, profile_image_url=None) for _ in range(2))
    db.query(main.ConnectProfile).filter_by(user_id=plain.id).update(
        {"main_image_url": "/uploads/main.jpg"})
    db.commit()
    people = main._people(db, [plain.id, bare.id])
    assert people[plain.id]["photo_url"] == "/uploads/main.jpg"
    assert people[bare.id]["photo_url"] is None


def test_gate_people_with_an_old_card_are_given_a_handle_that_lasts(db):
    """A card from before handles, linked to its account by address alone."""
    old = _person(db)
    db.query(main.ConnectProfile).filter_by(user_id=old.id).update(
        {"public_id": None, "user_id": None})
    db.commit()
    handle = main._people(db, [old.id])[old.id]["public_id"]
    assert handle
    with main.SessionLocal() as other:
        assert main._people(other, [old.id])[old.id]["public_id"] == handle
        assert main._resolve_subject(other, handle) == old.email


def _with_old_card(db, name="Asha"):
    """Somebody whose account is spelled with a capital and whose card is not,
    and is tied to the account by nothing else. The gate lets them in."""
    person = _person(db, name)
    db.query(main.User).filter_by(id=person.id).update(
        {"email": person.email.replace("@groups", "@Groups")})
    db.query(main.ConnectProfile).filter_by(user_id=person.id).update(
        {"user_id": None, "display_name": "Old name"})
    db.commit()
    return person


def test_gate_people_finds_an_old_card_written_in_another_case(db):
    """With the account's own name and picture, not what the card remembers."""
    old = _with_old_card(db)
    assert main._people(db, [old.id]) == {old.id: {
        "public_id": old.handle, "name": old.name, "photo_url": old.photo}}


def test_gate_people_prefers_the_card_tied_to_the_account(db):
    person = _person(db)
    db.add(main.ConnectProfile(
        user_email=person.email.replace("@groups", "@Groups"),
        display_name="Left behind", public_id=uuid.uuid4().hex))
    db.commit()
    assert main._people(db, [person.id])[person.id]["public_id"] == person.handle


def test_gate_people_never_guesses_between_two_accounts(legacy_case_twins, db):
    """Two accounts whose addresses differ only by case: an old card at that
    address could be either's, so neither is shown it, even when only one of
    them is asked for or still Active. A card tied by id is still theirs."""
    old = _with_old_card(db)
    twin = main.User(user_name=uuid.uuid4().hex, email=old.email,
                     password="x", role="User", status="Deleted")
    db.add(twin)
    db.commit()
    assert main._people(db, [old.id]) == {}
    twin.status = "Active"
    db.commit()
    assert main._people(db, [old.id, twin.id]) == {}
    db.query(main.ConnectProfile).filter_by(public_id=old.handle).update(
        {"user_id": old.id})
    db.commit()
    assert set(main._people(db, [old.id, twin.id])) == {old.id}


def test_gate_people_costs_the_same_for_one_and_for_thirty(db):
    for make in (_person, _with_old_card):
        ids = [make(db).id for _ in range(30)]
        one = _queries(db, lambda: main._people(db, ids[:1]))
        assert _queries(db, lambda: main._people(db, ids)) == one <= 3


# ── Making a group ───────────────────────────────────────────────────────────

client = TestClient(main.app)

GROUP_TABLES = (main.ConnectGroup, main.ConnectGroupMember,
                main.ConnectGroupKey, main.ConnectGroupMessage,
                main.ConnectGroupMessageLike, main.ConnectGroupAction)


def _create(person, invite=(), **fields):
    """The answer to this person asking for a group with `invite` in it."""
    body = {"name": "Skye in May", "client_id": uuid.uuid4().hex,
            "invite_ids": [getattr(p, "handle", p) for p in invite], **fields}
    # Written out here because the client's own encoder refuses text that is
    # not valid Unicode, which a phone's need not.
    return client.post("/api/connect/groups", content=json.dumps(body),
                       headers={**_headers(person),
                                "content-type": "application/json"})


def _friend(db, person, name="Ben", **account):
    """Somebody `person` is connected with."""
    friend = _person(db, name, **account)
    _match(db, person, friend)
    return friend


def _block(db, blocker, blocked):
    db.add(main.ConnectBlock(blocker_email=blocker.email,
                             blocked_email=blocked.email,
                             created_at=main._now_str()))
    db.commit()


def _spent(db, person, kind, times, hours_ago=1):
    """Use up some of a day's allowance."""
    at = datetime.now() - timedelta(hours=hours_ago)
    db.add_all(main.ConnectGroupAction(
        user_id=person.id, kind=kind,
        created_at=at.strftime("%Y-%m-%d %H:%M:%S")) for _ in range(times))
    db.commit()


def _rows(db):
    """How many rows each group table holds. Read afresh, not from memory."""
    db.rollback()
    return [db.query(table).count() for table in GROUP_TABLES]


def _members(db, group_id):
    db.rollback()
    return {m.user_id: m for m in db.query(main.ConnectGroupMember)
            .filter_by(group_id=group_id).populate_existing()}


def test_create_makes_the_group_its_admin_its_invitations_and_a_line(db):
    asha = _person(db)
    friends = [_friend(db, asha, name) for name in ("Ben", "Cy")]
    answer = _create(asha, friends, name="  Skye \n in May ")
    assert answer.status_code == 200, answer.text
    told = answer.json()
    group = db.query(main.ConnectGroup).filter_by(ref=told["ref"]).one()
    assert told == {"ref": group.ref, "name": "Skye in May",
                    "photo_url": None, "people": 1, "role": "admin"}
    assert "@" not in answer.text
    assert (group.created_by_id, group.name_set_by_id, group.key_version,
            group.closed_at) == (asha.id, asha.id, 1, None)

    line = db.query(main.ConnectGroupMessage).filter_by(
        group_id=group.id).one()
    assert (line.kind, line.text, line.subject_id, line.sender_id) == (
        "system", "created", asha.id, None)

    members = _members(db, group.id)
    assert set(members) == {asha.id} | {f.id for f in friends}
    mine = members[asha.id]
    assert (mine.role, mine.status, mine.first_key_version,
            mine.invited_by_id) == ("admin", "active", 1, None)
    assert mine.joined_at and mine.first_message_id <= line.id
    for friend in friends:
        row = members[friend.id]
        assert (row.role, row.status, row.invited_by_id) == (
            "member", "invited", asha.id)
        assert row.invited_at
        # Not in it yet, so nothing says from where they may read; and no
        # notice has gone out.
        assert (row.joined_at, row.first_message_id, row.first_key_version,
                row.notified_at) == (None, None, None, None)

    kinds = [a.kind for a in db.query(main.ConnectGroupAction)
             .filter_by(user_id=asha.id)]
    assert sorted(kinds) == ["create", "invite", "invite"]


def test_create_with_nobody_invited_yet(db):
    asha = _person(db)
    answer = _create(asha)
    assert (answer.status_code, answer.json()["people"]) == (200, 1)


def test_create_counts_a_handle_sent_twice_once(db):
    asha = _person(db)
    ben = _friend(db, asha)
    answer = _create(asha, [ben, ben])
    assert answer.status_code == 200, answer.text
    assert db.query(main.ConnectGroupMember).filter_by(
        user_id=ben.id).count() == 1
    assert db.query(main.ConnectGroupAction).filter_by(
        user_id=asha.id, kind="invite").count() == 1


def test_create_refuses_everyone_it_may_not_invite_in_the_same_words(db):
    """Were a block, a deleted account or a stranger told apart, one request
    would reveal who blocked whom. One bad handle also stops the good ones."""
    asha = _person(db)
    good, blocked, blocker, deleted = (_friend(db, asha) for _ in range(4))
    _block(db, asha, blocked)
    _block(db, blocker, asha)
    db.query(main.User).filter_by(id=deleted.id).update({"status": "Deleted"})
    db.commit()
    stranger = _person(db)
    before = _rows(db)
    answers = [_create(asha, [good, who]) for who in (
        stranger, uuid.uuid4().hex, blocked, blocker, deleted,
        # Not handles at all, and text no database can be asked about.
        "", "\ud800", stranger.email, asha)]
    assert {a.status_code for a in answers} == {400}
    assert len({a.content for a in answers}) == 1
    assert _rows(db) == before


def test_create_refuses_a_friend_whose_card_is_gone(db):
    asha = _person(db)
    ben = _friend(db, asha)
    db.query(main.ConnectProfile).filter_by(user_id=ben.id).delete()
    db.commit()
    assert _create(asha, [ben]).status_code == 400


def test_create_finds_matches_and_blocks_in_any_letter_case(db):
    """Connect tables keep addresses as they were sent, and an older pair can
    be stored the other way round because capitals sort first."""
    asha = _person(db)
    ben, cy = _person(db, "Ben"), _person(db, "Cy")
    for low, high in ((ben, asha), (asha, cy)):
        db.add(main.ConnectMatch(user_a=low.email.upper(), user_b=high.email,
                                 created_at=main._now_str()))
    db.commit()
    assert _create(asha, [ben, cy]).status_code == 200
    db.add(main.ConnectBlock(blocker_email=ben.email.upper(),
                             blocked_email=asha.email.upper()))
    db.commit()
    assert _create(asha, [ben]).status_code == 400
    assert _create(asha, [cy]).status_code == 200


def test_create_can_invite_a_friend_with_an_old_card(db):
    asha, old = _person(db), _with_old_card(db)
    _match(db, asha, old)
    assert _create(asha, [old]).status_code == 200
    assert db.query(main.ConnectGroupMember).filter_by(
        user_id=old.id, status="invited").count() == 1


def test_create_never_guesses_between_two_accounts(legacy_case_twins, db):
    """An old card at an address two accounts share could be either's."""
    asha, old = _person(db), _with_old_card(db)
    _match(db, asha, old)
    db.add(main.User(user_name=uuid.uuid4().hex, email=old.email,
                     password="x", role="User", status="Deleted"))
    db.commit()
    assert main._invitable(db, asha.email, asha.id, [old.handle]) == {}


def test_create_invites_someone_with_two_cards_once(db):
    """One card tied to the account, and one left behind at its address."""
    asha = _person(db)
    ben = _friend(db, asha)
    spare = uuid.uuid4().hex
    db.add(main.ConnectProfile(
        user_email=ben.email.replace("@groups", "@Groups"),
        display_name="Left behind", public_id=spare))
    db.commit()
    assert _create(asha, [ben.handle, spare]).status_code == 200
    assert db.query(main.ConnectGroupMember).filter_by(
        user_id=ben.id).count() == 1


def test_create_refuses_more_people_than_a_group_holds(db):
    asha = _person(db)
    before = _rows(db)
    full = [uuid.uuid4().hex for _ in range(50)]
    too_many, unknown = _create(asha, full), _create(asha, full[1:])
    assert (too_many.status_code, unknown.status_code) == (400, 400)
    assert "50" in too_many.json()["detail"]
    assert "50" not in unknown.json()["detail"]
    assert _rows(db) == before


def test_create_is_only_for_adults_with_a_card_and_no_restriction(db):
    teen = _person(db, dob=f"{time.localtime().tm_year - 15}-01-01")
    cardless = _person(db, card=False)
    before = _rows(db)
    assert client.post("/api/connect/groups", json={
        "name": "Skye", "client_id": uuid.uuid4().hex}).status_code == 401
    assert _create(teen).status_code == 403
    assert _create(cardless).status_code == 404
    for kind in ("connect_restricted", "suspended"):
        held = _person(db)
        db.add(main.ModerationAction(subject_email=held.email, kind=kind,
                                     created_at=main._iso_now()))
        db.commit()
        refused = _create(held)
        assert (refused.status_code, refused.json()["detail"]) == (
            403, main._RESTRICTED_COPY)
    assert _rows(db) == before


def test_create_refuses_a_name_it_cannot_show_without_quoting_it(db):
    asha = _person(db)
    before = _rows(db)
    for name in ("", "   ", "\u200b\u200d", "Q" * 61, "porn trip",
                 # Only a rude word once the invisible part is gone...
                 "po\u200brn trip",
                 # ...or once the parts a name may keep are looked past: a
                 # joiner, a mark, a letter that draws nothing...
                 "po\u200crn trip", "po\u200drn trip", "po\ufe0frn trip",
                 "po\u034frn trip", "po\u3164rn trip",
                 # ...and only a script tag then, too.
                 "Skye <scr\u200bipt>"):
        refused = _create(asha, name=name)
        assert refused.status_code == 400, name
        assert "name" in refused.json()["detail"].lower()
        if name.strip():
            assert name not in refused.json()["detail"]
            assert "porn" not in refused.text and "QQ" not in refused.text
    assert _rows(db) == before
    assert _create(asha, name="Q" * 60).status_code == 200


def test_create_refuses_an_absurd_name_before_working_through_it(db, monkeypatch):
    """The work is done under a lock other people wait for."""
    asha = _person(db)
    def _never(raw):
        raise AssertionError("the whole of it was worked through")
    monkeypatch.setattr(main.social_groups, "clean_name", _never)
    refused = _create(asha, name="Q" * 100_000)
    assert refused.status_code == 400
    assert "QQ" not in refused.text


def test_create_needs_the_phones_own_id_for_the_attempt(db):
    """And the refusal does not send the whole request back, name and all."""
    asha = _person(db)
    before = _rows(db)
    for bad in (None, "", "   ", "short", "x" * 65, "has spaces in it"):
        refused = _create(asha, client_id=bad)
        assert refused.status_code == 400, bad
        assert "Skye" not in refused.text
    refused = client.post("/api/connect/groups", json={"name": "Skye"},
                          headers=_headers(asha))
    assert refused.status_code == 400 and "Skye" not in refused.text
    assert _rows(db) == before


def test_create_again_with_the_same_id_answers_with_the_same_group(db):
    asha = _person(db)
    ben = _friend(db, asha)
    again = {"client_id": uuid.uuid4().hex}
    first = _create(asha, [ben], **again)
    assert first.status_code == 200, first.text
    # Even with both allowances gone: nothing new is being asked for.
    _spent(db, asha, "create", 10)
    _spent(db, asha, "invite", 50)
    before = _rows(db)
    retry = _create(asha, [ben], **again)
    assert (retry.status_code, retry.content) == (200, first.content)
    assert _rows(db) == before
    # The id is this person's own: somebody else's is another group.
    other = _create(_person(db), **again)
    assert other.status_code == 200
    assert other.json()["ref"] != first.json()["ref"]


def test_create_again_counts_the_people_in_it_now(db):
    asha = _person(db)
    ben, cy, dee = (_friend(db, asha) for _ in range(3))
    again = {"client_id": uuid.uuid4().hex}
    _create(asha, [ben, cy, dee], **again)
    group = db.query(main.ConnectGroup).filter_by(created_by_id=asha.id).one()
    for joined in (ben, cy):
        _set_member(db, group, joined, status="active")
    db.query(main.User).filter_by(id=cy.id).update({"status": "Deleted"})
    db.commit()
    assert _create(asha, **again).json()["people"] == 2


def test_create_again_after_the_group_closed_or_was_left_is_not_found(db):
    for closed in (True, False):
        asha = _person(db)
        again = {"client_id": uuid.uuid4().hex}
        assert _create(asha, **again).status_code == 200
        group = db.query(main.ConnectGroup).filter_by(
            created_by_id=asha.id).one()
        if closed:
            group.closed_at = main._now_str()
            db.commit()
        else:
            _set_member(db, group, asha, status="left")
        before = _rows(db)
        refused = _create(asha, **again)
        assert (refused.status_code, refused.json()) == (
            404, {"detail": "Group not found"})
        assert _rows(db) == before


def _erase_groups_of(db, person):
    """What is left of a group when its last member leaves: nothing."""
    ids = [i for (i,) in db.query(main.ConnectGroup.id).filter_by(
        created_by_id=person.id)]
    for column in (main.ConnectGroupMessage.group_id,
                   main.ConnectGroupMember.group_id, main.ConnectGroup.id):
        db.query(column.class_).filter(column.in_(ids)).delete(
            synchronize_session=False)
    db.commit()


def test_create_stops_at_ten_groups_a_day_even_if_they_are_gone(db):
    asha = _person(db)
    _spent(db, asha, "create", 9)
    _spent(db, asha, "create", 5, hours_ago=25)      # yesterday's do not count
    assert _create(asha).status_code == 200
    _erase_groups_of(db, asha)
    before = _rows(db)
    assert _create(asha).status_code == 429
    assert _rows(db) == before


def test_create_stops_at_fifty_invitations_a_day_even_if_they_are_gone(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha)
    _spent(db, asha, "invite", 48)
    _spent(db, asha, "invite", 5, hours_ago=25)
    assert _create(asha, [ben, cy]).status_code == 200
    _erase_groups_of(db, asha)
    before = _rows(db)
    assert _create(asha, [ben]).status_code == 429
    assert _rows(db) == before
    assert _create(asha).status_code == 200          # inviting nobody is free


def test_create_counts_this_requests_invitations_before_sending_any(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha)
    _spent(db, asha, "invite", 49)
    before = _rows(db)
    assert _create(asha, [ben, cy]).status_code == 429
    assert _rows(db) == before
    assert _create(asha, [ben]).status_code == 200


def test_create_costs_the_same_for_one_and_for_thirty(db):
    asha = _person(db)
    friends = [_friend(db, asha) for _ in range(30)]

    def queries(invite):
        main._TOKEN_VERSIONS.clear()     # or the second finds the session known
        return _queries(db, lambda: answers.append(_create(asha, invite)))

    answers = []
    assert queries(friends[:1]) == queries(friends)
    assert [a.status_code for a in answers] == [200, 200]


def _together(monkeypatch, *calls, at="_invitable"):
    """Send these at the same moment and return their answers. As two server
    processes would handle them: the lock inside this one is taken away, and
    each is held after its first look round until the other gets there too (or
    has shown, by not coming, that the database is making it wait). `at` names
    the function in main.py that is the look round."""
    monkeypatch.setattr(main, "_PAIR_LOCK", contextlib.nullcontext())
    meet, look = threading.Barrier(len(calls)), getattr(main, at)

    def look_then_wait(*args, **how):
        found = look(*args, **how)
        try:
            meet.wait(2)
        except threading.BrokenBarrierError:
            pass
        return found

    monkeypatch.setattr(main, at, look_then_wait)
    with ThreadPoolExecutor(len(calls)) as pool:
        return [f.result(60) for f in [pool.submit(c) for c in calls]]


def test_create_that_loses_a_race_with_its_own_retry_returns_that_group(
        db, monkeypatch):
    """SQLite has no row lock, so there the unique rule settles it."""
    asha = _person(db)
    ben = _friend(db, asha)
    again = {"client_id": uuid.uuid4().hex}
    monkeypatch.setattr(main, "_PAIR_LOCK", contextlib.nullcontext())
    look, winner = main._invitable, []

    def overtaken(*args):
        monkeypatch.setattr(main, "_invitable", look)
        winner.append(_create(asha, [ben], **again))
        return look(*args)

    monkeypatch.setattr(main, "_invitable", overtaken)
    loser = _create(asha, [ben], **again)
    assert winner[0].status_code == 200, winner[0].text
    assert (loser.status_code, loser.content) == (200, winner[0].content)
    assert db.query(main.ConnectGroup).filter_by(
        created_by_id=asha.id).count() == 1
    assert db.query(main.ConnectGroupAction).filter_by(
        user_id=asha.id).count() == 2


@pg_only
def test_create_twice_at_once_makes_one_group(PG, monkeypatch):
    """With one group left for today, so a retry that was counted would show."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben = _friend(db, asha)
        _spent(db, asha, "create", 9)
        again = {"client_id": uuid.uuid4().hex}
        answers = _together(monkeypatch, *[
            lambda: _create(asha, [ben], **again)] * 2)
        assert [a.status_code for a in answers] == [200, 200], answers
        assert answers[0].content == answers[1].content
        assert db.query(main.ConnectGroup).filter_by(
            created_by_id=asha.id).count() == 1


@pg_only
def test_create_two_at_once_cannot_share_the_last_of_the_day(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben = _friend(db, asha)
        _spent(db, asha, "create", 9)
        answers = _together(monkeypatch, *[lambda: _create(asha, [ben])] * 2)
        assert sorted(a.status_code for a in answers) == [200, 429]
        assert db.query(main.ConnectGroup).filter_by(
            created_by_id=asha.id).count() == 1


@pg_only
def test_create_two_people_inviting_each_other_at_once_both_succeed(
        PG, monkeypatch):
    """Each request holds its own account and points at the other's: with the
    wrong kind of lock they would wait for each other until one is killed."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben = _friend(db, asha)
        answers = _together(monkeypatch, lambda: _create(asha, [ben]),
                            lambda: _create(ben, [asha]))
        assert [a.status_code for a in answers] == [200, 200], answers


@pg_only
def test_create_refuses_the_same_on_postgres(PG, monkeypatch):
    """Postgres cannot even be asked about some text, which must not turn a
    refusal into an error."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        before = _rows(db)
        answers = [_create(asha, [who]) for who in (
            uuid.uuid4().hex, "\ud800", "a\u0000b", "caf\u00e9", "")]
        assert {(a.status_code, a.content) for a in answers[:2] + answers[3:]
                } == {(400, answers[0].content)}
        assert answers[2].status_code == 400
        assert _rows(db) == before


# ── My groups and invitations ────────────────────────────────────────────────

def _list(person):
    """What this person's phone is told, which never holds an address."""
    answer = client.get("/api/connect/groups", headers=_headers(person))
    assert answer.status_code == 200, answer.text
    assert "@" not in answer.text and BORN not in answer.text
    return answer.json()


def _listed(person):
    """Their only group."""
    (group,) = _list(person)["groups"]
    return group


def _say(db, group, sender, text="hello", **columns):
    """A message from `sender` (None: from nobody any more); returns its id."""
    row = main.ConnectGroupMessage(**{**dict(
        group_id=group.id, sender_id=sender and sender.id, kind="text",
        text=text, encrypted=False, created_at=main._now_str()), **columns})
    db.add(row)
    db.commit()
    return row.id


def _reading_from_the_start(db, admin, *members, **columns):
    """A group whose people joined before anything was said."""
    group = _group(db, admin, *members, **columns)
    for person in (admin, *members):
        _set_member(db, group, person, first_message_id=1)
    return group


def _invite(db, group, person, by=None, at="2026-12-01 10:00:00"):
    _join(db, group, person, status="invited")
    _set_member(db, group, person, invited_by_id=by and by.id, invited_at=at)


def test_list_is_empty_for_somebody_in_no_group(db):
    assert _list(_person(db)) == {"groups": [], "invitations": []}


def test_list_shows_a_group_just_made_and_its_invitation(db):
    asha = _person(db)
    ben = _friend(db, asha)
    made = _create(asha, [ben]).json()
    line = db.query(main.ConnectGroupMessage).filter_by(
        subject_id=asha.id).one()
    assert _list(asha) == {"invitations": [], "groups": [{
        **made, "muted": False, "unread": 0, "last_message": {
            "id": line.id, "kind": "system", "text": "created",
            "encrypted": False, "key_version": None, "mine": False,
            "sender_name": "Asha", "created_at": line.created_at,
            "deleted": False, "hidden": False}}]}
    invited_at = db.query(main.ConnectGroupMember.invited_at).filter_by(
        user_id=ben.id).scalar()
    assert _list(ben) == {"groups": [], "invitations": [{
        "ref": made["ref"], "name": made["name"], "photo_url": None,
        "people": 1, "invited_at": invited_at, "has_blocked": False,
        "invited_by": {"public_id": asha.handle, "name": "Asha",
                       "photo_url": asha.photo}}]}


def test_list_puts_the_latest_activity_first(db):
    asha, ben = _person(db), _person(db, "Ben")
    first, second, third = (
        _reading_from_the_start(db, asha, ben) for _ in range(3))
    # Nothing said in these two, so by when she joined, below the others.
    old, new = _group(db, asha), _group(db, asha)
    _set_member(db, old, asha, joined_at="2026-01-01 10:00:00")
    _set_member(db, new, asha, joined_at="2026-02-01 10:00:00")
    for group in (first, second, third, first):
        _say(db, group, ben)
    assert [g["ref"] for g in _list(asha)["groups"]] == [
        g.ref for g in (first, third, second, new, old)]


def test_list_puts_the_latest_invitation_first(db):
    asha, ben = _person(db), _person(db, "Ben")
    groups = [_group(db, asha) for _ in range(3)]
    for group, day in zip(groups, ("02", "03", "01")):
        _invite(db, group, ben, asha, at=f"2026-12-{day} 10:00:00")
    assert [i["ref"] for i in _list(ben)["invitations"]] == [
        groups[n].ref for n in (1, 0, 2)]


def test_list_never_shows_a_newcomer_an_earlier_message(db):
    asha, ben = _person(db), _person(db, "Ben")
    group = _reading_from_the_start(db, asha)
    before = _say(db, group, asha, "about Ben")
    _join(db, group, ben)
    _set_member(db, group, ben, first_message_id=before + 1)
    told = _listed(ben)
    assert (told["last_message"], told["unread"]) == (None, 0)
    # Nor one from before, if where he may read from was never written down.
    _set_member(db, group, ben, first_message_id=None)
    told = _listed(ben)
    assert (told["last_message"], told["unread"]) == (None, 0)
    _set_member(db, group, ben, first_message_id=before + 1)
    after = _say(db, group, asha, "welcome")
    told = _listed(ben)
    assert (told["last_message"]["id"], told["unread"]) == (after, 1)


def test_list_counts_only_what_others_said_since_the_last_read(db):
    asha, ben = _person(db), _person(db, "Ben")
    group = _reading_from_the_start(db, asha, ben)
    assert _listed(asha)["unread"] == 0
    first = _say(db, group, ben)
    _say(db, group, ben)
    _say(db, group, asha)
    _say(db, group, ben, deleted_at=main._now_str())
    _say(db, group, None, "joined", kind="system", subject_id=ben.id)
    # Nothing opened yet, so everything Ben said that is still there.
    assert (_listed(asha)["unread"], _listed(ben)["unread"]) == (2, 1)
    _set_member(db, group, asha, last_read_id=first)
    assert _listed(asha)["unread"] == 1
    # One group's count is not another's.
    _reading_from_the_start(db, asha, ben)
    assert sorted(g["unread"] for g in _list(asha)["groups"]) == [0, 1]


def test_list_sends_sealed_text_out_sealed(db):
    asha, ben = _person(db), _person(db, "Ben")
    group = _reading_from_the_start(db, asha, ben)
    said = _say(db, group, ben, "c2VhbGVk", encrypted=True, key_version=3)
    last = _listed(asha)["last_message"]
    assert {**last, "created_at": None} == {
        "id": said, "kind": "text", "text": "c2VhbGVk", "encrypted": True,
        "key_version": 3, "mine": False, "sender_name": "Ben",
        "created_at": None, "deleted": False, "hidden": False}
    assert _listed(ben)["last_message"] == {**last, "mine": True}


def test_list_shows_a_deleted_message_without_its_words(db):
    asha, ben = _person(db), _person(db, "Ben")
    group = _reading_from_the_start(db, asha, ben)
    _say(db, group, ben, "c2VhbGVk", encrypted=True, key_version=1,
         deleted_at=main._now_str())
    last = _listed(asha)["last_message"]
    # Not marked as sealed: the phone would try to open what is not there.
    assert (last["text"], last["deleted"], last["encrypted"],
            last["key_version"]) == (None, True, False, None)


def test_list_hides_somebody_the_caller_blocked_from_the_caller_alone(db):
    asha, ben, cy = _person(db), _person(db, "Ben"), _person(db, "Cy")
    group = _reading_from_the_start(db, asha, ben, cy)
    _say(db, group, asha, "from Asha")
    _say(db, group, ben, "c2VhbGVk", encrypted=True, key_version=1)
    before = {p.id: _listed(p) for p in (asha, ben, cy)}
    assert before[asha.id]["unread"] == before[ben.id]["unread"] == 1
    # Written in capitals, as an address in an older row can be.
    db.add(main.ConnectBlock(blocker_email=asha.email.upper(),
                             blocked_email=ben.email.upper()))
    db.commit()
    told = _listed(asha)
    assert told == {**before[asha.id], "unread": 0, "last_message": {
        **before[asha.id]["last_message"], "text": None, "hidden": True,
        "sender_name": None, "encrypted": False, "key_version": None}}
    # Ben's own answer would otherwise tell him he was blocked.
    assert _listed(ben) == before[ben.id]
    assert _listed(cy) == before[cy.id]
    # And what she says next still reaches him, with her name on it.
    _say(db, group, asha, "more from Asha")
    last = _listed(ben)["last_message"]
    assert (last["text"], last["sender_name"], last["hidden"]) == (
        "more from Asha", "Asha", False)


def test_list_names_nobody_who_is_gone(db):
    asha, ben = _person(db), _person(db, "Ben")
    group = _reading_from_the_start(db, asha, ben)
    _say(db, group, ben, "still here")
    assert (_listed(asha)["people"], _listed(asha)["unread"]) == (2, 1)
    db.query(main.User).filter_by(id=ben.id).update({"status": "Deleted"})
    db.commit()
    told = _listed(asha)
    assert (told["people"], told["last_message"]["sender_name"],
            told["last_message"]["text"]) == (1, None, "still here")
    # Erased: the message is no longer anybody's.
    _say(db, group, None, "from nobody")
    told = _listed(asha)
    assert (told["last_message"]["sender_name"], told["unread"]) == (None, 2)
    for subject, name in ((ben.id, None), (None, None), (asha.id, "Asha")):
        _say(db, group, None, "left", kind="system", subject_id=subject)
        last = _listed(asha)["last_message"]
        assert (last["text"], last["sender_name"]) == ("left", name)


def test_list_leaves_out_every_group_the_caller_is_not_in(db):
    asha, ben = _person(db), _person(db, "Ben")
    for status in ("declined", "cancelled", "left", "removed", "banished"):
        _join(db, _group(db, asha), ben, status=status, role="admin")
    for status in ("active", "invited"):
        _join(db, _group(db, asha, closed_at=main._now_str()), ben,
              status=status)
    _group(db, asha)
    assert _list(ben) == {"groups": [], "invitations": []}


def test_list_of_invitations_shows_no_messages_members_or_role(db):
    asha, ben, cy = _person(db), _person(db, "Ben"), _person(db, "Cy")
    group = _reading_from_the_start(db, asha, cy, photo_url="/uploads/g.jpg")
    _say(db, group, asha, "a secret plan")
    _invite(db, group, ben, asha)
    answer = client.get("/api/connect/groups", headers=_headers(ben))
    assert "secret" not in answer.text and "Cy" not in answer.text
    (told,) = _list(ben)["invitations"]
    assert set(told) == {"ref", "name", "photo_url", "people", "invited_at",
                         "invited_by", "has_blocked"}
    assert (told["photo_url"], told["people"]) == ("/uploads/g.jpg", 2)
    db.query(main.User).filter_by(id=asha.id).update({"status": "Suspended"})
    db.commit()
    (told,) = _list(ben)["invitations"]
    assert (told["invited_by"], told["people"]) == (None, 1)


def test_list_says_when_somebody_the_caller_blocked_is_in_the_group(db):
    asha, ben, cy, dee = (_person(db, n) for n in ("Asha", "Ben", "Cy", "Dee"))
    group = _group(db, asha, cy)
    _join(db, group, dee, status="left")
    _invite(db, group, ben, asha)

    def warned():
        (told,) = _list(ben)["invitations"]
        return told["has_blocked"]

    # Being blocked by somebody in it is never told, nor is a block of
    # somebody who is not in it any more.
    _block(db, cy, ben)
    _block(db, asha, ben)
    _block(db, ben, dee)
    assert warned() is False
    _block(db, ben, cy)
    assert warned() is True
    # The inviter counts even after leaving.
    db.query(main.ConnectBlock).filter_by(blocker_email=ben.email).delete()
    _set_member(db, group, asha, status="left")
    assert warned() is False
    _block(db, ben, asha)
    assert warned() is True


def test_list_says_whether_a_group_is_muted_now(db):
    asha = _person(db)
    group = _group(db, asha)
    hour = timedelta(hours=1)
    now = datetime.now()
    for muted, until, shown in (
            (False, None, False), (None, None, False), (True, None, True),
            (True, (now + hour).isoformat(), True),
            (True, (now - hour).isoformat(), False),
            (False, (now + hour).isoformat(), False)):
        _set_member(db, group, asha, muted=muted, muted_until=until)
        assert _listed(asha)["muted"] is shown, (muted, until)


def test_list_is_for_adults_with_a_card_even_if_restricted(db):
    assert client.get("/api/connect/groups").status_code == 401
    teen = _person(db, dob=f"{time.localtime().tm_year - 15}-01-01")
    for person, status in ((teen, 403), (_person(db, card=False), 404)):
        assert client.get("/api/connect/groups",
                          headers=_headers(person)).status_code == status
    held = _person(db)
    group = _group(db, held)
    db.add(main.ModerationAction(subject_email=held.email,
                                 kind="connect_restricted",
                                 created_at=main._iso_now()))
    db.commit()
    assert _listed(held)["ref"] == group.ref


def test_list_copes_with_a_card_that_has_no_handle_yet(db):
    """Giving it one commits, in the middle of building the answer."""
    asha, ben = _person(db), _person(db, "Ben")
    group = _reading_from_the_start(db, asha, ben)
    _say(db, group, ben)
    _invite(db, _group(db, ben), asha, ben)
    db.query(main.ConnectProfile).filter_by(user_id=ben.id).update(
        {"public_id": None})
    db.commit()
    told = _list(asha)
    assert told["groups"][0]["last_message"]["sender_name"] == "Ben"
    assert told["invitations"][0]["invited_by"]["public_id"]


@pg_only
def test_list_is_the_same_on_postgres(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        test_list_never_shows_a_newcomer_an_earlier_message(db)
        test_list_counts_only_what_others_said_since_the_last_read(db)
        test_list_hides_somebody_the_caller_blocked_from_the_caller_alone(db)
        test_list_says_when_somebody_the_caller_blocked_is_in_the_group(db)
        test_list_puts_the_latest_activity_first(db)


# ── Inviting people, and taking an invitation back ───────────────────────────

NO_INVITATION = (404, {"detail": "Invitation not found"})


def _send_invites(person, group, invite):
    """The answer to this person inviting `invite` (people or handles)."""
    return client.post(
        f"/api/connect/groups/{getattr(group, 'ref', group)}/invites",
        # Written out for the reason _create gives.
        content=json.dumps({"ids": [getattr(p, "handle", p) for p in invite]}),
        headers={**_headers(person), "content-type": "application/json"})


def _cancel(person, group, invited):
    return client.delete(
        f"/api/connect/groups/{getattr(group, 'ref', group)}/invites/"
        f"{getattr(invited, 'handle', invited)}", headers=_headers(person))


def _told(answer):
    return answer.status_code, answer.json()


def _standing(db, group, person):
    """Every column of this person's row in the group."""
    row = _members(db, group.id)[person.id]
    return {c.name: getattr(row, c.name) for c in row.__table__.columns}


def _everything(db):
    """Every membership, counted action, message and group, to show that
    nothing changed."""
    db.rollback()
    return [db.execute(table.__table__.select().order_by(table.id)).all()
            for table in (main.ConnectGroupMember, main.ConnectGroupAction,
                          main.ConnectGroupMessage, main.ConnectGroup)]


def _invites_counted(db, person):
    db.rollback()
    return db.query(main.ConnectGroupAction).filter_by(
        user_id=person.id, kind="invite").count()


def _days_ago(days, seconds=0):
    at = datetime.now() - timedelta(days=days, seconds=seconds)
    return at.strftime("%Y-%m-%d %H:%M:%S")


def _fill(db, group, places, status="active"):
    """Put this many new people in the group."""
    for _ in range(places):
        _join(db, group, _person(db, "Filler"), status=status)


def _restrict(db, person):
    db.add(main.ModerationAction(subject_email=person.email,
                                 kind="connect_restricted",
                                 created_at=main._iso_now()))
    db.commit()


def test_invite_adds_friends_who_then_see_the_invitation(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _group(db, asha)
    answer = _send_invites(asha, group, [cy, ben, cy])
    assert _told(answer) == (200, {"invited": [cy.handle, ben.handle],
                                   "people": 1, "open_invitations": 2})
    for friend in (ben, cy):
        row = _standing(db, group, friend)
        assert row.pop("invited_at") and row.pop("id")
        assert row == {
            "group_id": group.id, "user_id": friend.id, "role": "member",
            "status": "invited", "invited_by_id": asha.id, "declines": 0,
            "muted": False, **dict.fromkeys((
                "notified_at", "responded_at", "joined_at", "first_message_id",
                "first_key_version", "last_read_id", "left_at",
                "muted_until"))}
        assert _list(friend)["invitations"][0]["ref"] == group.ref
    assert _invites_counted(db, asha) == 2
    # An invitation puts no line in the chat.
    assert db.query(main.ConnectGroupMessage).filter_by(
        group_id=group.id).count() == 0


def test_invite_is_for_admins_and_nobody_outside_learns_of_the_group(db):
    asha = _person(db)
    member, invited, outsider, left = (_friend(db, asha) for _ in range(4))
    group = _group(db, asha, member)
    _join(db, group, invited, status="invited")
    _join(db, group, left, status="left", role="admin")
    friend = _person(db)
    for person in (member, invited, outsider, left):
        _match(db, person, friend)
    before = _everything(db)
    for act in (lambda who, where: _send_invites(who, where, [friend]),
                lambda who, where: _cancel(who, where, invited)):
        assert act(member, group).status_code == 403
        for person in (invited, outsider, left):
            assert _told(act(person, group)) == _told(
                act(person, "made-up")) == (404, {"detail": "Group not found"})
    assert client.post(f"/api/connect/groups/{group.ref}/invites",
                       json={"ids": [friend.handle]}).status_code == 401
    assert client.delete(f"/api/connect/groups/{group.ref}/invites/"
                         f"{invited.handle}").status_code == 401
    assert _everything(db) == before


def test_invite_needs_someone_and_no_more_than_a_group_holds(db):
    asha = _person(db)
    group = _group(db, asha)
    many = [uuid.uuid4().hex for _ in range(50)]
    before = _everything(db)
    for bad in ([], many):
        refused = _send_invites(asha, group, bad)
        assert refused.status_code == 400 and "49" in refused.json()["detail"]
    # Forty-nine are looked at, and a repeat is not one more.
    refused = _send_invites(asha, group, many[1:] * 2)
    assert _told(refused) == (400, {"detail": main._GROUP_INVITE_COPY})
    assert _everything(db) == before


def test_invite_refuses_everyone_it_may_not_invite_in_the_same_words(db):
    """In the words of making a group, and one bad handle stops the good ones."""
    asha = _person(db)
    good, blocked, blocker, deleted = (_friend(db, asha) for _ in range(4))
    _block(db, asha, blocked)
    _block(db, blocker, asha)
    db.query(main.User).filter_by(id=deleted.id).update({"status": "Deleted"})
    db.commit()
    stranger = _person(db)
    group = _group(db, asha)
    before = _everything(db)
    for who in (stranger, uuid.uuid4().hex, blocked, blocker, deleted,
                "", "\ud800", "a\u0000b", stranger.email, asha):
        assert _told(_send_invites(asha, group, [good, who])) == (
            400, {"detail": main._GROUP_INVITE_COPY}), who
    assert _everything(db) == before


def test_invite_skips_whoever_is_in_or_invited_already(db):
    """The admin's screen may be out of date, or this may be a retry."""
    asha = _person(db)
    ben, cy, dee = (_friend(db, asha) for _ in range(3))
    group = _group(db, asha, ben)
    assert _send_invites(asha, group, [cy]).json()["invited"] == [cy.handle]
    before = _everything(db)
    # Even with nothing left for today: nothing is being sent.
    _spent(db, asha, "invite", 48)
    assert _told(_send_invites(asha, group, [cy, ben])) == (
        200, {"invited": [], "people": 2, "open_invitations": 1})
    assert _everything(db)[0] == before[0]
    assert _invites_counted(db, asha) == 49
    # One left, and only the new one uses it.
    assert _told(_send_invites(asha, group, [ben, cy, dee])) == (
        200, {"invited": [dee.handle], "people": 2, "open_invitations": 2})
    assert _invites_counted(db, asha) == 50


def test_invite_reaches_somebody_with_two_cards_once(db):
    asha = _person(db)
    ben = _friend(db, asha)
    spare = uuid.uuid4().hex
    db.add(main.ConnectProfile(
        user_email=ben.email.replace("@groups", "@Groups"),
        display_name="Left behind", public_id=spare))
    db.commit()
    group = _group(db, asha)
    assert _told(_send_invites(asha, group, [ben.handle, spare])) == (
        200, {"invited": [ben.handle], "people": 1, "open_invitations": 1})
    assert _invites_counted(db, asha) == 1
    # Either card leads to the invitation.
    assert _cancel(asha, group, spare).status_code == 200


def test_invite_after_a_decline_waits_and_never_says_why(db):
    """Too soon and never again are told apart by nothing in the answer, and
    neither says that the person declined."""
    asha = _person(db)
    good, soon, final, gone = (_friend(db, asha) for _ in range(4))
    group = _group(db, asha)
    _join(db, group, soon, status="declined")
    _set_member(db, group, soon, declines=1, responded_at=_days_ago(7, -60))
    _join(db, group, final, status="declined")
    _set_member(db, group, final, declines=2, responded_at=_days_ago(400))
    # Twice is final whatever came after, a cancelled invitation included.
    _join(db, group, gone, status="cancelled")
    _set_member(db, group, gone, declines=2, responded_at=_days_ago(400))
    before = _everything(db)
    answers = [_send_invites(asha, group, [good, who])
               for who in (soon, final, gone)]
    assert {a.status_code for a in answers} == {409}
    assert len({a.content for a in answers}) == 1
    assert "declin" not in answers[0].text.lower()
    assert _everything(db) == before

    _set_member(db, group, soon, responded_at=_days_ago(7, 1))
    assert _send_invites(asha, group, [good, soon]).json()["invited"] == [
        good.handle, soon.handle]
    row = _standing(db, group, soon)
    assert (row["status"], row["declines"]) == ("invited", 1)


def test_invite_fills_the_last_place_and_refuses_the_next(db):
    asha = _person(db)
    ben, cy, dee = (_friend(db, asha) for _ in range(3))
    group = _group(db, asha)
    _fill(db, group, 30)
    _fill(db, group, 17, status="invited")
    _fill(db, group, 3, status="left")               # who hold no place
    before = _everything(db)
    refused = _send_invites(asha, group, [ben, cy, dee])
    assert refused.status_code == 409 and "50" in refused.json()["detail"]
    assert _everything(db) == before
    assert _told(_send_invites(asha, group, [ben, cy])) == (
        200, {"invited": [ben.handle, cy.handle], "people": 31,
              "open_invitations": 19})
    before = _everything(db)
    assert _send_invites(asha, group, [dee]).status_code == 409
    assert _everything(db) == before
    # A full group still answers a retry.
    assert _told(_send_invites(asha, group, [ben]))[1]["invited"] == []


def test_invite_keeps_the_place_of_somebody_who_may_still_come_back(db):
    """A deleted account can be restored for 30 days, and its membership or
    invitation with it, which must not make 51."""
    asha = _person(db)
    ben = _friend(db, asha)
    group = _group(db, asha)
    _fill(db, group, 47)
    for status in ("active", "invited"):
        _join(db, group, _person(db, status="Deleted"), status=status)
    refused = _send_invites(asha, group, [ben])
    assert refused.status_code == 409


def test_invite_stops_at_fifty_a_day(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha)
    group = _group(db, asha)
    _spent(db, asha, "invite", 49)
    _spent(db, asha, "invite", 5, hours_ago=25)
    before = _everything(db)
    refused = _send_invites(asha, group, [ben, cy])
    assert _told(refused) == (
        429, {"detail": main._GROUP_ALLOWANCES["invite"][1]})
    assert _everything(db) == before
    assert _send_invites(asha, group, [ben]).status_code == 200
    assert _send_invites(asha, group, [cy]).status_code == 429


def test_invite_cancelled_and_sent_again_counts_twice(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _group(db, asha)
    _join(db, group, ben, status="declined")
    answered, notified = _days_ago(9), _days_ago(9, 60)
    _set_member(db, group, ben, declines=1, responded_at=answered,
                notified_at=notified)
    kept = {"declines": 1, "responded_at": answered, "notified_at": notified}
    for status, act in (("invited", lambda: _send_invites(asha, group, [ben])),
                        ("cancelled", lambda: _cancel(asha, group, ben))) * 2:
        answer = act()
        assert answer.status_code == 200, answer.text
        row = _standing(db, group, ben)
        assert row["status"] == status
        assert {k: row[k] for k in kept} == kept
        assert len(_list(ben)["invitations"]) == (status == "invited")
    assert _told(answer) == (200, {"ok": True, "open_invitations": 0})
    assert _invites_counted(db, asha) == 2


def test_invite_gives_somebody_coming_back_a_fresh_start(db):
    """Where they read from before, or what they were, must not outlast their
    leaving: they would see what was said while they were away."""
    asha = _person(db)
    group = _group(db, asha)
    for status in ("left", "removed"):
        ben, cy = _friend(db, asha), _friend(db, asha)
        _join(db, group, ben, status=status, role="admin")
        before = dict(
            invited_by_id=cy.id, invited_at=_days_ago(30), joined_at=_days_ago(30),
            first_message_id=3, first_key_version=1, last_read_id=9,
            left_at=_days_ago(1), muted=True, muted_until=_days_ago(-1),
            declines=1, responded_at=_days_ago(30), notified_at=_days_ago(30))
        _set_member(db, group, ben, **before)
        was = _standing(db, group, ben)
        # Together with somebody new.
        assert _send_invites(asha, group, [cy, ben]).json()["invited"] == [
            cy.handle, ben.handle]
        row = _standing(db, group, ben)
        assert row.pop("invited_at") > was.pop("invited_at")
        assert row == {**was, "status": "invited", "role": "member",
                       "invited_by_id": asha.id, "muted": False,
                       **dict.fromkeys((
                           "joined_at", "first_message_id", "last_read_id",
                           "first_key_version", "left_at", "muted_until"))}


def test_invite_that_is_not_open_cannot_be_cancelled(db):
    """All one answer, so it does not say who answered how."""
    asha = _person(db)
    group = _group(db, asha)
    others = []
    for status in ("active", "declined", "cancelled", "left", "removed"):
        others.append(_friend(db, asha))
        _join(db, group, others[-1], status=status)
    # Invited, but to another group.
    elsewhere = _friend(db, asha)
    _join(db, _group(db, asha), elsewhere, status="invited")
    before = _everything(db)
    for who in (*others, elsewhere, asha, _person(db), uuid.uuid4().hex,
                "a%00b", "%20", "%ED%A0%80"):
        assert _told(_cancel(asha, group, who)) == NO_INVITATION, who
    assert _everything(db) == before


def test_invite_can_be_cancelled_whatever_became_of_the_person(db):
    """No longer friends, blocked, deleted, or with a card from long ago."""
    asha = _person(db)
    unmatched, blocked, blocker = (_friend(db, asha) for _ in range(3))
    deleted, old = _friend(db, asha), _with_old_card(db)
    group = _group(db, asha)
    everyone = [unmatched, blocked, blocker, deleted, old]
    for person in everyone:
        _join(db, group, person, status="invited")
    db.query(main.ConnectMatch).filter(main.ConnectMatch.user_a.in_(
        [asha.email, unmatched.email]), main.ConnectMatch.user_b.in_(
        [asha.email, unmatched.email])).delete(synchronize_session=False)
    _block(db, asha, blocked)
    _block(db, blocker, asha)
    db.query(main.User).filter_by(id=deleted.id).update({"status": "Deleted"})
    db.commit()
    # Four to begin with: a deleted account is not shown as waiting.
    for person, still_open in zip(everyone, (3, 2, 1, 1, 0)):
        assert _told(_cancel(asha, group, person)) == (
            200, {"ok": True, "open_invitations": still_open})
        assert _standing(db, group, person)["status"] == "cancelled"


def test_invite_is_never_cancelled_on_a_guess_between_two_accounts(
        legacy_case_twins, db):
    asha, old = _person(db), _with_old_card(db)
    group = _group(db, asha)
    _join(db, group, old, status="invited")
    db.add(main.User(user_name=uuid.uuid4().hex, email=old.email,
                     password="x", role="User", status="Active"))
    db.commit()
    assert _told(_cancel(asha, group, old)) == NO_INVITATION


def test_invite_is_closed_to_a_restricted_admin_but_cancelling_is_not(db):
    """Taking one back reaches nobody."""
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha)
    group = _group(db, asha)
    _join(db, group, ben, status="invited")
    _restrict(db, asha)
    before = _everything(db)
    assert _told(_send_invites(asha, group, [cy])) == (
        403, {"detail": main._RESTRICTED_COPY})
    assert _everything(db) == before
    assert _cancel(asha, group, ben).status_code == 200


def test_invite_costs_the_same_for_one_and_for_thirty(db):
    asha = _person(db)
    friends = [_friend(db, asha) for _ in range(30)]
    back = [_friend(db, asha) for _ in range(15)]
    first, second = _group(db, asha), _group(db, asha)
    for group in (first, second):
        for person in back:
            _join(db, group, person, status="left")

    def queries(group, invite):
        main._TOKEN_VERSIONS.clear()     # or the second finds the session known
        return _queries(db, lambda: answers.append(
            _send_invites(asha, group, invite)))

    answers = []
    assert queries(first, friends[:1]) == queries(second, friends)
    # Tomorrow, or the day's fifty would run out.
    db.query(main.ConnectGroupAction).filter_by(user_id=asha.id).delete()
    db.commit()
    assert queries(first, [friends[1], back[0]]) == queries(
        first, friends[2:17] + back[1:])
    assert [a.status_code for a in answers] == [200] * 4


@pg_only
def test_invite_by_two_admins_into_the_last_place_lets_one_in(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha, dee = _person(db), _person(db, "Dee")
        ben, cy = _friend(db, asha), _friend(db, dee)
        group = _group(db, asha)
        _join(db, group, dee, role="admin")
        _fill(db, group, 47)
        answers = _together(monkeypatch,
                            lambda: _send_invites(asha, group, [ben]),
                            lambda: _send_invites(dee, group, [cy]))
        assert sorted(a.status_code for a in answers) == [200, 409]
        assert len(_members(db, group.id)) == 50
        assert _invites_counted(db, asha) + _invites_counted(db, dee) == 1


@pg_only
def test_invite_by_two_admins_of_one_person_makes_one_invitation(
        PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha, dee = _person(db), _person(db, "Dee")
        ben = _friend(db, asha)
        _match(db, dee, ben)
        group = _group(db, asha)
        _join(db, group, dee, role="admin")
        answers = _together(monkeypatch,
                            lambda: _send_invites(asha, group, [ben]),
                            lambda: _send_invites(dee, group, [ben]))
        assert [a.status_code for a in answers] == [200, 200], answers
        assert sorted(a.json()["invited"] for a in answers) == [
            [], [ben.handle]]
        assert len(_members(db, group.id)) == 3
        assert _invites_counted(db, asha) + _invites_counted(db, dee) == 1


@pg_only
def test_invite_of_each_other_into_two_groups_at_once_both_succeed(
        PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben = _friend(db, asha)
        hers, his = _group(db, asha), _group(db, ben)
        answers = _together(monkeypatch,
                            lambda: _send_invites(asha, hers, [ben]),
                            lambda: _send_invites(ben, his, [asha]))
        assert [a.status_code for a in answers] == [200, 200], answers


@pg_only
def test_invite_of_somebody_erased_meanwhile_is_not_an_error(PG, monkeypatch):
    """Erasing an account takes no lock on the groups it was asked into."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    allowed = main._refuse_over_group_allowance
    with PG() as db:
        asha = _person(db)
        for been_before in (False, True):
            ben, cy = _friend(db, asha), _friend(db, asha)
            group = _group(db, asha)
            if been_before:
                _join(db, group, ben, status="left")
            before = _everything(db)

            def erased_meanwhile(*args):
                with PG() as other:
                    other.query(main.ConnectProfile).filter_by(
                        user_id=ben.id).delete()
                    other.query(main.User).filter_by(id=ben.id).delete()
                    other.commit()
                return allowed(*args)

            monkeypatch.setattr(main, "_refuse_over_group_allowance",
                                erased_meanwhile)
            refused = _send_invites(asha, group, [cy, ben])
            monkeypatch.setattr(main, "_refuse_over_group_allowance", allowed)
            assert _told(refused) == (409, {"detail": "Please try again."})
            after = _everything(db)
            assert after[0] == [r for r in before[0] if r.user_id != ben.id]
            assert after[1] == before[1]


@pg_only
def test_invite_answers_the_same_on_postgres(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        test_invite_refuses_everyone_it_may_not_invite_in_the_same_words(db)
        test_invite_gives_somebody_coming_back_a_fresh_start(db)
        test_invite_that_is_not_open_cannot_be_cancelled(db)
        test_invite_can_be_cancelled_whatever_became_of_the_person(db)
        test_invite_costs_the_same_for_one_and_for_thirty(db)


# ── Answering an invitation ──────────────────────────────────────────────────

NO_GROUP = (404, {"detail": "Group not found"})


def _answer(person, group, how):
    """What this person gets for "accept" or "decline"."""
    return client.post(
        f"/api/connect/groups/{getattr(group, 'ref', group)}/{how}",
        headers=_headers(person))


def _lines(db, group):
    """What the server added to the chat: (id, what, about whom)."""
    db.rollback()
    msg = main.ConnectGroupMessage
    return [tuple(row) for row in db.query(msg.id, msg.text, msg.subject_id)
            .filter_by(group_id=group.id, kind="system").order_by(msg.id)]


def test_accept_joins_from_this_moment_on(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _reading_from_the_start(db, asha, key_version=3)
    before = _say(db, group, asha, "about Ben")
    _send_invites(asha, group, [ben])
    was = _standing(db, group, ben)
    answer = _answer(ben, group, "accept")
    assert _told(answer) == (200, {
        "ref": group.ref, "name": "Skye in May", "photo_url": None,
        "people": 2, "role": "member"})

    ((line, what, whom),) = _lines(db, group)
    assert (what, whom) == ("joined", ben.id) and line > before
    row = _standing(db, group, ben)
    assert row["joined_at"] and row["joined_at"] == row["responded_at"]
    assert row == {**was, "status": "active", "joined_at": row["joined_at"],
                   "responded_at": row["joined_at"], "first_message_id": line,
                   "last_read_id": line, "first_key_version": 3}

    # His own line is all there is, and nothing is waiting for him.
    told = _list(ben)
    assert told["invitations"] == []
    (mine,) = told["groups"]
    last = mine.pop("last_message")
    assert mine == {**answer.json(), "muted": False, "unread": 0}
    assert (last["id"], last["kind"], last["text"], last["sender_name"]) == (
        line, "system", "joined", "Ben")
    after = _say(db, group, asha, "welcome")
    told = _listed(ben)
    assert (told["last_message"]["id"], told["unread"]) == (after, 1)
    # With all of that out of the way, still nothing from before he joined.
    db.query(main.ConnectGroupMessage).filter(
        main.ConnectGroupMessage.id.in_([line, after])).delete()
    db.commit()
    told = _listed(ben)
    assert (told["last_message"], told["unread"]) == (None, 0)


def test_accept_again_gets_the_same_answer_and_changes_nothing(db):
    """The first answer may never have reached the phone."""
    asha = _person(db)
    ben = _friend(db, asha)
    group = _group(db, asha)
    _send_invites(asha, group, [ben])
    first = _answer(ben, group, "accept")
    before = _everything(db)
    again = _answer(ben, group, "accept")
    assert (again.status_code, again.content) == (200, first.content)
    assert _everything(db) == before
    assert len(_lines(db, group)) == 1
    # Nor is an admin who asks made a plain member.
    assert _answer(asha, group, "accept").json()["role"] == "admin"
    assert _everything(db) == before


@pytest.mark.parametrize("how", ["accept", "decline"])
def test_accept_and_decline_need_an_open_invitation(db, how):
    """Otherwise the made-up group's answer to the letter, so asking tells
    nobody whether the group is still there."""
    asha = _person(db)
    group, closed = _group(db, asha), _group(db, asha)
    outside = [(group, _person(db))]
    for status in ("declined", "left", "removed"):
        outside.append((group, _person(db)))
        _join(db, group, outside[-1][1], status=status, role="admin")
    taken_back = _friend(db, asha)
    _send_invites(asha, group, [taken_back])
    assert _cancel(asha, group, taken_back).status_code == 200
    outside.append((group, taken_back))
    for status in ("invited", "active"):
        outside.append((closed, _person(db)))
        _join(db, closed, outside[-1][1], status=status)
    db.query(main.ConnectGroup).filter_by(id=closed.id).update(
        {"closed_at": main._now_str()})
    db.commit()
    if how == "decline":
        outside.append((group, asha))      # in it, so it is too late to say no
    before = _everything(db)
    for where, person in outside:
        refused = _answer(person, where, how)
        assert _told(refused) == NO_GROUP
        for made_up in (uuid.uuid4().hex, "a%00b", "%20"):
            other = _answer(person, made_up, how)
            assert (refused.status_code, refused.content) == (
                other.status_code, other.content)
    assert client.post(
        f"/api/connect/groups/{group.ref}/{how}").status_code == 401
    assert _everything(db) == before


def test_accept_is_closed_to_somebody_restricted_but_decline_is_not(db):
    """Joining reaches others; saying no reaches nobody."""
    asha = _person(db)
    ben = _friend(db, asha)
    group = _group(db, asha)
    _send_invites(asha, group, [ben])
    _restrict(db, ben)
    before = _everything(db)
    assert _told(_answer(ben, group, "accept")) == (
        403, {"detail": main._RESTRICTED_COPY})
    assert _everything(db) == before
    assert _told(_answer(ben, group, "decline")) == (200, {"ok": True})
    assert _standing(db, group, ben)["status"] == "declined"


def test_decline_shows_the_inviter_nothing(db):
    asha = _person(db)
    ben, cy, dee = (_friend(db, asha) for _ in range(3))
    group = _reading_from_the_start(db, asha)
    _say(db, group, asha)
    _fill(db, group, 47)
    _send_invites(asha, group, [ben, cy])
    # A count that was never written down is none.
    _set_member(db, group, cy, declines=None)
    seen, was = _list(asha), _standing(db, group, ben)
    before = _everything(db)
    assert _send_invites(asha, group, [dee]).status_code == 409   # it is full
    for person in (ben, cy):
        assert _told(_answer(person, group, "decline")) == (200, {"ok": True})
        assert _list(person) == {"groups": [], "invitations": []}
        assert _standing(db, group, person)["declines"] == 1
    row = _standing(db, group, ben)
    assert row["responded_at"]
    assert row == {**was, "status": "declined", "declines": 1,
                   "responded_at": row["responded_at"]}

    assert _list(asha) == seen
    assert _everything(db)[1:] == before[1:]     # the group, and what was said
    assert db.query(main.ConnectNotification).filter_by(
        user_email=asha.email).count() == 0
    # Only the place is free again.
    assert _send_invites(asha, group, [dee]).status_code == 200


def test_decline_a_second_time_is_final(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _group(db, asha)
    for days in (8, 400):
        assert _send_invites(asha, group, [ben]).json()["invited"] == [
            ben.handle]
        assert _answer(ben, group, "decline").status_code == 200
        # The same day is too soon, whichever time it was.
        assert _send_invites(asha, group, [ben]).status_code == 409
        _set_member(db, group, ben, responded_at=_days_ago(days))
    assert _standing(db, group, ben)["declines"] == 2
    assert _told(_send_invites(asha, group, [ben])) == (
        409, {"detail": main._GROUP_NOT_NOW_COPY})


def test_accept_after_coming_back_starts_from_the_new_joining_point(db):
    """And as a member, even for somebody who was an admin before."""
    asha = _person(db)
    ben = _friend(db, asha)
    group = _reading_from_the_start(db, asha)
    then = _say(db, group, asha, "while he was here")
    _join(db, group, ben, status="left", role="admin")
    _set_member(db, group, ben, first_message_id=1, first_key_version=1,
                last_read_id=then, declines=1, responded_at=_days_ago(30))
    _say(db, group, asha, "while he was away")
    db.query(main.ConnectGroup).filter_by(id=group.id).update(
        {"key_version": 2})
    db.commit()
    _send_invites(asha, group, [ben])
    assert _answer(ben, group, "accept").json()["role"] == "member"
    ((line, _, _),) = _lines(db, group)
    row = _standing(db, group, ben)
    assert (row["role"], row["first_message_id"], row["last_read_id"],
            row["first_key_version"], row["declines"]) == (
                "member", line, line, 2, 1)
    told = _listed(ben)
    assert (told["last_message"]["id"], told["unread"]) == (line, 0)


def test_accept_into_a_group_without_an_admin_gives_it_one(db):
    """The only admin deleted their account while the invitation was open, so
    the newcomer may be the only person there."""
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha)
    group = _group(db, asha, _person(db, status="Deleted"))
    _send_invites(asha, group, [ben, cy])
    _account(db, asha, "Deleted")
    answer = _answer(ben, group, "accept")
    assert _told(answer) == (200, {
        "ref": group.ref, "name": "Skye in May", "photo_url": None,
        "people": 1, "role": "admin"})
    joined, promoted = _lines(db, group)
    assert (joined[1:], promoted[1:]) == (("joined", ben.id),
                                          ("made_admin", ben.id))
    row = _standing(db, group, ben)
    assert (row["role"], row["first_message_id"]) == ("admin", joined[0])
    assert (_listed(ben)["role"], _listed(ben)["unread"]) == ("admin", 0)
    before = _everything(db)
    assert _answer(ben, group, "accept").content == answer.content
    assert _everything(db) == before

    # From then on there is one, and if the first comes back there are two.
    assert _answer(cy, group, "accept").json()["role"] == "member"
    _account(db, asha, "Active")
    assert _admins(db, group) == {asha.id, ben.id}


def test_accept_gives_a_missing_admins_place_to_the_longest_standing(db):
    asha, dee = _person(db), _person(db)
    ben = _friend(db, asha)
    group = _group(db, asha, dee)
    _set_member(db, group, dee, joined_at=_days_ago(5))
    _send_invites(asha, group, [ben])
    _account(db, asha, "Deleted")
    assert _answer(ben, group, "accept").json()["role"] == "member"
    assert _admins(db, group) == {asha.id, dee.id}


@pg_only
@pytest.mark.parametrize("rival", ["cancel", "decline"])
@pytest.mark.parametrize("first", ["accept", "rival"])
def test_accept_racing_a_cancel_or_a_decline_lets_one_win(
        PG, monkeypatch, rival, first):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben = _friend(db, asha)
        group = _group(db, asha)
        _send_invites(asha, group, [ben])
        calls = [lambda: _answer(ben, group, "accept"),
                 lambda: (_cancel(asha, group, ben) if rival == "cancel"
                          else _answer(ben, group, "decline"))]
        if first == "rival":
            calls.reverse()
        answers = _together(monkeypatch, *calls, at="_group_for")
        if first == "rival":
            answers.reverse()
        joined, other = map(_told, answers)
        status = _standing(db, group, ben)["status"]
        if joined[0] == 200:
            assert other == (NO_INVITATION if rival == "cancel" else NO_GROUP)
            assert status == "active" and len(_lines(db, group)) == 1
        else:
            assert (joined, other[0]) == (NO_GROUP, 200)
            assert status == {"cancel": "cancelled",
                              "decline": "declined"}[rival]
            assert _lines(db, group) == []


@pg_only
def test_accept_twice_at_once_joins_once(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben = _friend(db, asha)
        group = _group(db, asha)
        _send_invites(asha, group, [ben])
        answers = _together(monkeypatch, *[
            lambda: _answer(ben, group, "accept")] * 2, at="_group_for")
        assert [a.status_code for a in answers] == [200, 200], answers
        assert answers[0].content == answers[1].content
        ((line, _, _),) = _lines(db, group)
        assert _standing(db, group, ben)["first_message_id"] == line


def _until_blocking(PG, pid):
    """Return once some request is waiting for what connection `pid` holds."""
    deadline = time.time() + 30
    with PG() as watching:
        while not watching.execute(text(
                "SELECT count(*) FROM pg_locks WHERE NOT granted "
                "AND :pid = ANY(pg_blocking_pids(pid))"), {"pid": pid}).scalar():
            assert time.time() < deadline, "nobody waited"
            time.sleep(0.02)


def _overtaken_by(PG, change, call):
    """The answer to `call` when it arrives after `change(session)` was made
    but before it was committed, and has to wait for it."""
    with ThreadPoolExecutor(1) as pool, PG() as changing:
        change(changing)
        changing.flush()
        answer = pool.submit(call)
        _until_blocking(PG, changing.connection().exec_driver_sql(
            "SELECT pg_backend_pid()").scalar())
        changing.commit()
        return answer.result(60)


@pg_only
def test_accept_racing_a_close_leaves_nobody_in_a_closed_group(
        PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben = _friend(db, asha)

        def close(session):
            main._lock_group(session, group.id).closed_at = main._now_str()

        def closed_meanwhile():
            with PG() as other:
                close(other)
                other.commit()

        group = _group(db, asha)
        _send_invites(asha, group, [ben])
        assert _told(_overtaken_by(
            PG, close, lambda: _answer(ben, group, "accept"))) == NO_GROUP
        assert _standing(db, group, ben)["status"] == "invited"
        assert _lines(db, group) == []

        # And at the same moment, where either may be first.
        group = _group(db, asha)
        _send_invites(asha, group, [ben])
        joined, _ = _together(
            monkeypatch, lambda: _answer(ben, group, "accept"),
            closed_meanwhile, at="_group_for")
        assert joined.status_code in (200, 404)
        assert len(_lines(db, group)) == (joined.status_code == 200)
        assert _told(_answer(ben, group, "accept")) == NO_GROUP
        for person in (asha, ben):
            assert _list(person) == {"groups": [], "invitations": []}


@pg_only
def test_accept_never_shows_a_message_that_was_already_on_its_way(
        PG, monkeypatch):
    """Sent before the newcomer joined, saved after: its number is lower than
    their line's, so it stays out of sight however late it lands."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
        group = _reading_from_the_start(db, asha)
        _send_invites(asha, group, [ben, cy])

        # Written and not committed: joining waits for it.
        assert _overtaken_by(
            PG, lambda session: session.add(main.ConnectGroupMessage(
                group_id=group.id, sender_id=asha.id, kind="text",
                text="about Ben", created_at=main._now_str())),
            lambda: _answer(ben, group, "accept")).status_code == 200
        assert _listed(ben)["unread"] == 0
        assert _listed(ben)["last_message"]["text"] == "joined"

        # Numbered and not yet written: joining cannot know of it.
        number = db.execute(text("SELECT nextval(pg_get_serial_sequence("
                                 "'connect_group_messages', 'id'))")).scalar()
        assert _answer(cy, group, "accept").status_code == 200
        _say(db, group, asha, "about Cy", id=number)
        assert number < _standing(db, group, cy)["first_message_id"]
        assert _listed(cy)["unread"] == 0
        assert _listed(cy)["last_message"]["text"] == "joined"


@pg_only
def test_accept_misses_nothing_sent_while_it_was_being_saved(PG, monkeypatch):
    """Sent once the newcomer's line is written but not committed: the message
    comes after the line, so it is theirs to read and is waiting for them."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    sizes, sent = main._group_sizes, []
    with PG() as db, ThreadPoolExecutor(1) as pool:
        asha = _person(db)
        ben = _friend(db, asha)
        group = _reading_from_the_start(db, asha)
        _send_invites(asha, group, [ben])

        def send():
            with PG() as other:
                return _say(other, group, asha, "is Ben here yet?")

        def sent_meanwhile(session, *args):
            monkeypatch.setattr(main, "_group_sizes", sizes)
            sent.append(pool.submit(send))
            _until_blocking(PG, session.execute(
                text("SELECT pg_backend_pid()")).scalar())
            return sizes(session, *args)

        monkeypatch.setattr(main, "_group_sizes", sent_meanwhile)
        assert _answer(ben, group, "accept").status_code == 200
        message = sent[0].result(60)
        told = _listed(ben)
        assert (told["last_message"]["id"], told["unread"]) == (message, 1)


@pg_only
def test_accept_and_decline_are_the_same_on_postgres(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        test_accept_joins_from_this_moment_on(db)
        test_accept_again_gets_the_same_answer_and_changes_nothing(db)
        for how in ("accept", "decline"):
            test_accept_and_decline_need_an_open_invitation(db, how)
        test_decline_shows_the_inviter_nothing(db)
        test_decline_a_second_time_is_final(db)
        test_accept_after_coming_back_starts_from_the_new_joining_point(db)
        test_accept_into_a_group_without_an_admin_gives_it_one(db)


# ── Leaving, removing, roles ─────────────────────────────────────────────────

NO_MEMBER = (404, {"detail": "Member not found"})
DONE = (200, {"ok": True})


def _in_group(person, method, group, path, **body):
    """The answer to this person's request about the group, sent with `body`
    when there is one."""
    return client.request(
        method, f"/api/connect/groups/{getattr(group, 'ref', group)}/{path}",
        # Written out for the reason _create gives.
        **({"content": json.dumps(body)} if body else {}),
        headers={**_headers(person), "content-type": "application/json"})


def _leave(person, group, **successor):
    return _in_group(person, "POST", group, "leave", **successor)


def _remove(person, group, whom):
    return _in_group(person, "DELETE", group,
                     f"members/{getattr(whom, 'handle', whom)}")


def _set_role(person, group, whom, role):
    return _in_group(person, "PUT", group,
                     f"members/{getattr(whom, 'handle', whom)}/role", role=role)


def _admins(db, group):
    """The account ids of the admins among its active members."""
    return {uid for uid, m in _members(db, group.id).items()
            if (m.status, m.role) == ("active", "admin")}


def _version(db, group):
    db.rollback()
    return db.query(main.ConnectGroup.key_version).filter_by(
        id=group.id).scalar()


def _events(db, group):
    """What the server added to the chat, without the numbers."""
    return [(what, whom) for _, what, whom in _lines(db, group)]


def _account(db, person, status):
    """Delete or restore an account, as far as groups can tell."""
    db.query(main.User).filter_by(id=person.id).update({"status": status})
    db.commit()
    main._TOKEN_VERSIONS.clear()


def _is_live(db, person):
    """Whether this person's account is there to sign in with."""
    return db.query(main.User.status).filter_by(
        id=person.id).scalar() == "Active"


def _joined(db, *in_order):
    """Give these (group, person) pairs joining times a day apart, the first
    the earliest."""
    for n, (group, person) in enumerate(in_order):
        _set_member(db, group, person, joined_at=_days_ago(90 - n))


def test_leave_remove_and_role_are_only_for_who_may(db):
    """A member may leave and no more, and nobody outside learns that the group
    is there."""
    asha = _person(db)
    member, other, invited, outsider, left, removed = (
        _person(db) for _ in range(6))
    group = _group(db, asha, member, other)
    for person, status in ((invited, "invited"), (left, "left"),
                           (removed, "removed")):
        _join(db, group, person, status=status, role="admin")
    before = _everything(db)
    acts = {"leave": lambda who, where: _leave(who, where),
            "remove": lambda who, where: _remove(who, where, other),
            "set_role": lambda who, where: _set_role(who, where, other,
                                                     "admin")}
    for act, call in acts.items():
        for person in (invited, outsider, left, removed):
            refused, made_up = call(person, group), call(person, "made-up")
            assert _told(refused) == NO_GROUP
            assert refused.content == made_up.content
        if act != "leave":
            assert call(member, group).status_code == 403
        # The rules in social/groups.py say the same.
        assert social_groups.can("member", act) == (act == "leave")
        assert social_groups.can("admin", act)
    for method, path in (("POST", "leave"),
                         ("DELETE", f"members/{other.handle}"),
                         ("PUT", f"members/{other.handle}/role")):
        assert client.request(
            method, f"/api/connect/groups/{group.ref}/{path}",
            json={"role": "admin"}).status_code == 401
    assert _everything(db) == before

    assert _told(_set_role(asha, group, other, "admin")) == (
        200, {"ok": True, "role": "admin"})
    assert _told(_remove(asha, group, other)) == (
        200, {"ok": True, "people": 2})
    assert _told(_leave(member, group)) == DONE


def test_leave_remove_and_role_are_open_to_somebody_restricted(db):
    """They reach nobody, and a restricted person must be able to get out."""
    asha = _person(db)
    ben, cy = _person(db), _person(db)
    group = _group(db, asha, ben, cy)
    _restrict(db, asha)
    assert _set_role(asha, group, ben, "admin").status_code == 200
    assert _remove(asha, group, cy).status_code == 200
    assert _told(_leave(asha, group)) == DONE


def test_leave_changes_the_key_and_says_so_in_the_chat(db):
    asha, ben = _person(db), _person(db)
    group = _group(db, asha, ben, key_version=4)
    _set_member(db, group, ben, declines=1, responded_at=_days_ago(3))
    was = _standing(db, group, ben)
    # Only an admin's place needs filling, so whom he names is not looked at.
    assert _told(_leave(ben, group, successor_id="nobody")) == DONE
    row = _standing(db, group, ben)
    assert row["left_at"]
    assert row == {**was, "status": "left", "left_at": row["left_at"]}
    assert _events(db, group) == [("left", ben.id)]
    assert (_version(db, group), _admins(db, group)) == (5, {asha.id})
    assert _listed(asha)["people"] == 1

    before = _everything(db)
    assert _told(_leave(ben, group)) == NO_GROUP
    assert _everything(db) == before


def test_leave_by_one_of_two_admins_makes_nobody_admin(db):
    asha, ben, cy = _person(db), _person(db), _person(db)
    group = _group(db, asha, cy)
    _join(db, group, ben, role="admin")
    assert _told(_leave(asha, group, successor_id=cy.handle)) == DONE
    assert _admins(db, group) == {ben.id}
    assert _events(db, group) == [("left", asha.id)]


def test_leave_by_the_only_admin_hands_over_to_whom_they_name(db):
    asha, ben, cy = _person(db), _person(db), _person(db)
    group = _group(db, asha, ben, cy)
    _joined(db, (group, asha), (group, ben), (group, cy))
    # An admin whose account is deleted cannot run the group meanwhile.
    away = _person(db, status="Deleted")
    _join(db, group, away, role="admin")
    assert _told(_leave(asha, group, successor_id=cy.handle)) == DONE
    assert _admins(db, group) == {cy.id, away.id}
    assert _events(db, group) == [("left", asha.id), ("made_admin", cy.id)]
    assert _version(db, group) == 2
    assert _listed(cy)["role"] == "admin"


def test_leave_by_the_only_admin_falls_to_the_longest_standing(db):
    asha, ben, cy, dee = (_person(db) for _ in range(4))
    away, suspended = (_person(db, status=s) for s in ("Deleted", "Suspended"))
    group = _group(db, asha, away, suspended, dee, cy, ben)
    _joined(db, *[(group, p) for p in (away, suspended, asha, cy, dee, ben)])
    _join(db, group, _person(db), status="invited")
    assert _told(_leave(asha, group)) == DONE
    assert _admins(db, group) == {cy.id}
    # Two who joined at the same moment: the lower number, whatever the order.
    same = _days_ago(50)
    for person in (ben, dee):
        _set_member(db, group, person, joined_at=same)
    assert _told(_leave(cy, group, successor_id=None)) == DONE
    assert _admins(db, group) == {ben.id} and ben.id < dee.id
    assert _events(db, group) == [("left", asha.id), ("made_admin", cy.id),
                                  ("left", cy.id), ("made_admin", ben.id)]


def test_leave_naming_somebody_who_cannot_take_over_writes_nothing(db):
    asha, ben = _person(db), _person(db)
    group = _group(db, asha, ben)
    cannot = [asha, _person(db), uuid.uuid4().hex, "", "\ud800", "a\x00b"]
    for status in ("invited", "declined", "cancelled", "left", "removed"):
        cannot.append(_person(db))
        _join(db, group, cannot[-1], status=status)
    for status in ("Deleted", "Suspended"):
        cannot.append(_person(db, status=status))
        _join(db, group, cannot[-1])
    before = _everything(db)
    answers = [_leave(asha, group, successor_id=getattr(who, "handle", who))
               for who in cannot]
    assert {(a.status_code, a.content) for a in answers} == {
        (409, answers[0].content)}
    assert _everything(db) == before
    # Even when nobody else is left: she meant to hand the group over, not to
    # have it erased.
    alone = _group(db, asha)
    before = _everything(db)
    assert _leave(asha, alone, successor_id=ben.handle).status_code == 409
    assert _everything(db) == before


def test_leave_with_only_deleted_accounts_left_keeps_the_group(db):
    """They may be restored within 30 days, and must not come back to a group
    that nobody can run."""
    asha = _person(db)
    ben, cy = (_person(db, status="Deleted") for _ in range(2))
    group = _group(db, asha, cy, ben)
    _joined(db, (group, asha), (group, ben), (group, cy))
    _say(db, group, asha)
    assert _told(_leave(asha, group)) == DONE
    assert _admins(db, group) == {ben.id}
    assert _events(db, group) == [("left", asha.id), ("made_admin", ben.id)]
    _account(db, ben, "Active")
    mine = _listed(ben)
    assert (mine["role"], mine["people"]) == ("admin", 1)

    # One of them is an admin already, so nobody has to be made one.
    _account(db, ben, "Deleted")
    group = _group(db, asha, ben)
    _join(db, group, cy, role="admin")
    assert _told(_leave(asha, group)) == DONE
    assert _admins(db, group) == {cy.id}
    assert _events(db, group) == [("left", asha.id)]


def test_leave_by_the_last_person_erases_the_group(db, monkeypatch):
    ran = []

    def run_now(job_id):
        # The file must not go before the group is really gone, nor hold up
        # everybody else's request while it does.
        with main.SessionLocal() as other:
            ran.append((job_id, other.query(main.ConnectGroup).filter_by(
                ref=gone.ref).count(), main._PAIR_LOCK.locked()))

    monkeypatch.setattr(main, "_run_media_job_now", run_now)
    asha = _person(db)
    ben, cy, dee = (_friend(db, asha) for _ in range(3))
    photo = f"/uploads/{uuid.uuid4().hex}.jpg"

    def furnished(*invite):
        """A group holding a row of every kind."""
        ref = _create(asha, invite).json()["ref"]
        group = SimpleNamespace(ref=ref, id=db.query(
            main.ConnectGroup.id).filter_by(ref=ref).scalar())
        assert _answer(ben, group, "accept").status_code == 200
        for sender in (asha, ben, None):
            db.add(main.ConnectGroupMessageLike(
                message_id=_say(db, group, sender), user_id=asha.id))
        for version in (1, 2):
            db.add(main.ConnectGroupKey(group_id=group.id, version=version,
                                        wrapped_key="x"))
        db.add(main.SafetyReport(reporter_email=ben.email, group_id=group.id,
                                 reason="spam"))
        db.commit()
        return group

    furnished(ben)
    before = _rows(db)
    gone = furnished(ben, cy, dee)
    db.query(main.ConnectGroup).filter_by(id=gone.id).update(
        {"photo_url": photo})
    db.commit()
    assert _answer(cy, gone, "decline").status_code == 200
    assert _told(_leave(ben, gone)) == DONE
    # Dee's invitation is still open, and goes with the group.
    assert _told(_leave(asha, gone)) == DONE

    after = _rows(db)
    assert after[:-1] == before[:-1]
    assert after[-1] == before[-1] + 4           # one group, three invitations
    assert _list(dee) == {"groups": [], "invitations": []}
    assert db.query(main.SafetyReport).filter_by(group_id=gone.id).count() == 1
    (job,) = db.query(main.MediaDeletionJob).filter(
        main.MediaDeletionJob.all_keys.contains(photo.split("/")[-1]))
    assert [r for r in ran if r[0]] == [(job.id, 0, False)]
    for person in (asha, ben, cy, dee):
        assert _told(_leave(person, gone)) == NO_GROUP


def test_remove_takes_somebody_out_and_tells_the_group(db):
    asha = _person(db)
    ben, cy, dee = _person(db), _person(db, "Cy"), _person(db)
    group = _group(db, asha, ben, dee, key_version=2)
    _join(db, group, cy, role="admin")
    _set_member(db, group, cy, declines=1, responded_at=_days_ago(3))
    was = _standing(db, group, cy)
    # Admins are equal, so one may remove another, whoever made the group.
    assert _told(_remove(asha, group, cy)) == (200, {"ok": True, "people": 3})
    row = _standing(db, group, cy)
    assert row["left_at"]
    assert row == {**was, "status": "removed", "role": "member",
                   "left_at": row["left_at"]}
    assert _told(_remove(asha, group, ben)) == (200, {"ok": True, "people": 2})
    assert _events(db, group) == [("removed", cy.id), ("removed", ben.id)]
    assert (_version(db, group), _admins(db, group)) == (4, {asha.id})


def test_remove_works_whatever_became_of_the_person(db):
    asha = _person(db)
    blocked, blocker = _person(db), _person(db)
    deleted, old = _person(db, status="Deleted"), _with_old_card(db)
    group = _group(db, asha, blocked, blocker, deleted, old)
    _block(db, asha, blocked)
    _block(db, blocker, asha)
    # A deleted account was not counted to begin with.
    for person, people in ((blocked, 3), (blocker, 2), (deleted, 2), (old, 1)):
        assert _told(_remove(asha, group, person)) == (
            200, {"ok": True, "people": people})
        assert _standing(db, group, person)["status"] == "removed"


def test_remove_and_role_find_only_members(db):
    """All one answer, so it does not say who was invited or how they
    answered."""
    asha = _person(db)
    group = _group(db, asha)
    others = [_person(db), uuid.uuid4().hex, "a%00b", "%20", "%ED%A0%80"]
    for status in ("invited", "declined", "cancelled", "left", "removed"):
        others.append(_person(db))
        _join(db, group, others[-1], status=status)
    others.append(_person(db))
    _group(db, asha, others[-1])                 # a member, but of another one
    deleted = _person(db, status="Deleted")
    _join(db, group, deleted)
    before = _everything(db)
    for who in others:
        assert _told(_remove(asha, group, who)) == NO_MEMBER, who
        assert _told(_set_role(asha, group, who, "admin")) == NO_MEMBER, who
    # Nobody can be put in charge while their account is deleted.
    for role in ("admin", "member"):
        assert _told(_set_role(asha, group, deleted, role)) == NO_MEMBER
    refused = _remove(asha, group, asha)
    assert refused.status_code == 400 and "leave" in refused.json()["detail"]
    assert _everything(db) == before


def test_leave_or_remove_shuts_every_door(db):
    """What a former member gets is what a made-up group gives them."""
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha)
    group = _group(db, asha)
    for person in (ben, cy):
        _join(db, group, person, role="admin")
    assert _told(_leave(ben, group)) == DONE
    assert _remove(asha, group, cy).status_code == 200
    before = _everything(db)
    for person in (ben, cy):
        assert _list(person) == {"groups": [], "invitations": []}
        for call in (lambda where: _send_invites(person, where, [asha]),
                     lambda where: _cancel(person, where, asha),
                     lambda where: _answer(person, where, "accept"),
                     lambda where: _answer(person, where, "decline"),
                     lambda where: _leave(person, where),
                     lambda where: _remove(person, where, asha),
                     lambda where: _set_role(person, where, asha, "member")):
            refused, made_up = call(group), call("made-up")
            assert _told(refused) == NO_GROUP
            assert refused.content == made_up.content
    assert _everything(db) == before


@pytest.mark.parametrize("how", ["leave", "remove"])
def test_leave_or_remove_then_a_new_invitation_starts_clean(db, how):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _reading_from_the_start(db, asha)
    _send_invites(asha, group, [ben])
    assert _answer(ben, group, "decline").status_code == 200
    _set_member(db, group, ben, responded_at=_days_ago(8))
    _send_invites(asha, group, [ben])
    assert _answer(ben, group, "accept").status_code == 200
    assert _set_role(asha, group, ben, "admin").status_code == 200
    first = _standing(db, group, ben)
    assert (_leave(ben, group) if how == "leave"
            else _remove(asha, group, ben)).status_code == 200
    _say(db, group, asha, "while he was away")

    # At once: only a decline makes somebody wait.
    assert _send_invites(asha, group, [ben]).json()["invited"] == [ben.handle]
    assert _answer(ben, group, "accept").json()["role"] == "member"
    row = _standing(db, group, ben)
    line = _lines(db, group)[-1][0]
    assert line > first["first_message_id"]
    assert (row["first_message_id"], row["last_read_id"], row["left_at"],
            row["first_key_version"], row["declines"]) == (
                line, line, None, 2, 1)
    assert _listed(ben)["unread"] == 0


def test_role_changes_hands_and_the_key_stays(db):
    asha, ben = _person(db), _person(db)
    group = _group(db, asha, ben)
    was = _standing(db, group, ben)

    def told(who, whom, role):
        answer = _told(_set_role(who, group, whom, role))
        assert answer == (200, {"ok": True, "role": role})

    told(asha, ben, "admin")
    assert _standing(db, group, ben) == {**was, "role": "admin"}
    told(ben, asha, "member")            # admins are equal
    told(ben, asha, "admin")
    told(asha, asha, "member")           # and one may step down
    assert _admins(db, group) == {ben.id}
    assert _events(db, group) == [
        ("made_admin", ben.id), ("unmade_admin", asha.id),
        ("made_admin", asha.id), ("unmade_admin", asha.id)]
    assert _version(db, group) == 1


def test_role_that_is_theirs_already_writes_nothing(db):
    asha, ben = _person(db), _person(db)
    group = _group(db, asha, ben)
    before = _everything(db)
    for person, role in ((asha, "admin"), (ben, "member")):
        assert _told(_set_role(asha, group, person, role)) == (
            200, {"ok": True, "role": role})
    assert _everything(db) == before


def test_role_is_never_taken_from_the_only_admin(db):
    asha, ben = _person(db), _person(db)
    group = _group(db, asha, ben)
    # One who is away does not count.
    _join(db, group, _person(db, status="Deleted"), role="admin")
    before = _everything(db)
    refused = _set_role(asha, group, asha, "member")
    assert refused.status_code == 409 and "admin" in refused.json()["detail"]
    for role in ("owner", "Admin", "", "\ud800"):
        assert _set_role(asha, group, ben, role).status_code == 400, role
    assert _everything(db) == before


def _wrong_with_groups(db, people):
    """What must never be true of any group these people made."""
    db.rollback()
    ids = [p.id for p in people]
    groups = {i for (i,) in db.query(main.ConnectGroup.id).filter(
        main.ConnectGroup.created_by_id.in_(ids))}
    rows = db.query(main.ConnectGroupMember.group_id,
                    main.ConnectGroupMember.status,
                    main.ConnectGroupMember.role, main.User.status).join(
        main.User, main.User.id == main.ConnectGroupMember.user_id).filter(
        main.ConnectGroupMember.user_id.in_(ids)).all()
    wrong = [f"{group}: rows of an erased group"
             for group in {row[0] for row in rows} - groups]
    for group in groups:
        inside = [(role, account) for where, status, role, account in rows
                  if (where, status) == (group, "active")]
        live = [role for role, account in inside if account == "Active"]
        if not inside:
            wrong.append(f"{group}: nobody in it")
        elif "admin" not in (live or [role for role, _ in inside]):
            wrong.append(f"{group}: nobody to run it")
    return wrong


@pytest.mark.parametrize("seed", [1, 2, 3])
def test_leave_remove_and_role_in_any_order_never_lose_the_admin(
        db, monkeypatch, seed):
    """Five people doing anything at all in two groups, while their accounts
    are deleted and restored."""
    rng = random.Random(seed)
    people = [_person(db, name) for name in ("Asha", "Ben", "Cy", "Dee", "Eli")]
    for n, person in enumerate(people):
        for other in people[:n]:
            _match(db, person, other)
    versions, seen = {}, collections.Counter()    # of the groups there are
    # A clock that goes by steps, so that who joined first, and so the whole
    # walk, is the same every time. Four steps a second: some join together.
    start, step = datetime.now(), 0
    monkeypatch.setattr(main, "_now_str", lambda: (
        start + timedelta(seconds=step // 4)).strftime("%Y-%m-%d %H:%M:%S"))

    def act_on(ref, act, who, whom):
        return {
            "invite": lambda: _send_invites(who, ref, [whom]),
            "accept": lambda: _answer(who, ref, "accept"),
            "leave": lambda: _leave(who, ref),
            "leave to": lambda: _leave(who, ref, successor_id=whom.handle),
            "remove": lambda: _remove(who, ref, whom),
            "role": lambda: _set_role(who, ref, whom,
                                      rng.choice(["admin", "member"])),
        }[act]()

    def likely(ref, act):
        """Mostly somebody whom the group lets do this, or most of the walk
        would be refusals."""
        group_id = db.query(main.ConnectGroup.id).filter_by(ref=ref).scalar()
        standing = _members(db, group_id)
        able = [p for p in people if _is_live(db, p) and p.id in standing and (
            standing[p.id].status == "invited" if act == "accept" else
            standing[p.id].status == "active" and (
                act.startswith("leave") or standing[p.id].role == "admin"))]
        return rng.choice(able if able and rng.random() < .8 else people)

    def delete_or_restore(person):
        _account(db, person, "Deleted" if _is_live(db, person) else "Active")
        # What deleting or restoring an account does for each of its groups.
        for (group_id,) in db.query(main.ConnectGroupMember.group_id).filter_by(
                user_id=person.id, status="active").all():
            main._ensure_admin(db, main._lock_group(db, group_id))
            db.commit()

    for step in range(300):
        # Or the day's allowance would run out.
        db.query(main.ConnectGroupAction).filter(
            main.ConnectGroupAction.user_id.in_([p.id for p in people])).delete()
        db.commit()
        who, whom = rng.choice(people), rng.choice(people)
        if len(versions) < 2:
            act = "create"
            answer = _create(who, [p for p in people if p is not who
                                   and _is_live(db, p)])
            if answer.status_code == 200:
                versions[answer.json()["ref"]] = 1
        else:
            ref = rng.choice(list(versions))
            act = rng.choice(["invite", "invite", "invite", "accept", "accept",
                              "accept", "leave", "leave to", "remove", "role",
                              "role", "account"])
            if act == "account":
                delete_or_restore(whom)
                assert _wrong_with_groups(db, people) == [], (step, act)
                continue
            who = likely(ref, act)
            answer = act_on(ref, act, who, whom)
            if answer.status_code == 200 and act in ("leave", "leave to",
                                                     "remove"):
                versions[ref] += 1
        seen[act, answer.status_code] += 1
        assert answer.status_code in (200, 400, 401, 403, 404, 409), answer.text
        assert _wrong_with_groups(db, people) == [], (step, act)
        now = dict(db.query(main.ConnectGroup.ref, main.ConnectGroup.key_version)
                   .filter(main.ConnectGroup.ref.in_(versions)).all())
        seen["erased"] += len(versions) - len(now)
        versions = {ref: v for ref, v in versions.items() if ref in now}
        assert now == versions, (step, act)
    # Or the walk proved nothing.
    for what in [(act, 200) for act in ("create", "invite", "accept", "leave",
                                        "leave to", "remove", "role")] + [
            ("leave to", 409), ("role", 409), "erased"]:
        assert seen[what], (what, seen)


@pg_only
@pytest.mark.parametrize("others", [0, 2])
def test_leave_by_the_last_two_admins_at_once_keeps_one_or_erases(
        PG, monkeypatch, others):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha, ben = _person(db), _person(db)
        group = _group(db, asha, *[_person(db) for _ in range(others)])
        _join(db, group, ben, role="admin")
        answers = _together(monkeypatch, lambda: _leave(asha, group),
                            lambda: _leave(ben, group), at="_group_for")
        assert [_told(a) for a in answers] == [DONE, DONE]
        if others:
            assert len(_admins(db, group)) == 1
            assert _version(db, group) == 3
            assert [what for what, _ in _events(db, group)] == [
                "left", "left", "made_admin"]
        else:
            assert _members(db, group.id) == {} and _version(db, group) is None


@pg_only
def test_remove_of_each_other_at_once_leaves_one_admin(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha, ben = _person(db), _person(db)
        group = _group(db, asha)
        _join(db, group, ben, role="admin")
        answers = _together(monkeypatch, lambda: _remove(asha, group, ben),
                            lambda: _remove(ben, group, asha), at="_group_for")
        assert sorted(map(_told, answers), key=lambda a: a[0]) == [
            (200, {"ok": True, "people": 1}), NO_GROUP]
        assert len(_admins(db, group)) == 1 and _version(db, group) == 2


@pg_only
def test_role_given_up_by_both_admins_at_once_leaves_one(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha, ben = _person(db), _person(db)
        group = _group(db, asha)
        _join(db, group, ben, role="admin")
        answers = _together(
            monkeypatch, lambda: _set_role(asha, group, asha, "member"),
            lambda: _set_role(ben, group, ben, "member"), at="_group_for")
        assert sorted(a.status_code for a in answers) == [200, 409]
        assert len(_admins(db, group)) == 1


@pg_only
@pytest.mark.parametrize("first", ["leave", "joining"])
def test_leave_by_the_last_person_as_another_joins(PG, monkeypatch, first):
    """Either the newcomer is in it and runs it, or there is no group."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben = _friend(db, asha)
        group = _group(db, asha)
        _send_invites(asha, group, [ben])
        calls = [lambda: _leave(asha, group),
                 lambda: _answer(ben, group, "accept")]
        if first == "joining":
            calls.reverse()
        answers = _together(monkeypatch, *calls, at="_group_for")
        if first == "joining":
            answers.reverse()
        left, joined = answers
        assert _told(left) == DONE
        if joined.status_code == 200:
            assert _admins(db, group) == {ben.id}
            assert _events(db, group) == [
                ("joined", ben.id), ("left", asha.id), ("made_admin", ben.id)]
        else:
            assert _told(joined) == NO_GROUP
            assert _members(db, group.id) == {}
            assert _list(ben) == {"groups": [], "invitations": []}


@pg_only
def test_leave_remove_and_role_are_the_same_on_postgres(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        test_leave_by_the_only_admin_falls_to_the_longest_standing(db)
        test_leave_naming_somebody_who_cannot_take_over_writes_nothing(db)
        test_leave_with_only_deleted_accounts_left_keeps_the_group(db)
        with monkeypatch.context() as patched:
            test_leave_by_the_last_person_erases_the_group(db, patched)
        test_remove_and_role_find_only_members(db)
        test_role_changes_hands_and_the_key_stays(db)
        test_leave_remove_and_role_in_any_order_never_lose_the_admin(
            db, monkeypatch, 4)
