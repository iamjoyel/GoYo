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
import io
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
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305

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
from PIL import Image  # noqa: E402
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
            (main.ChatKey.user_email, emails),
            (main.UserMasterKey.user_email, emails),
            (main.ConnectBlock.blocker_email, emails),
            (main.ConnectNotification.user_email, emails),
            (main.ModerationAction.subject_email, emails),
            (main.SafetyReport.reporter_email, emails),
            (main.ConnectProfile.user_email, emails),
            (main.User.id, ids)):
        key = func.lower(column) if values is emails else column
        db.query(column.class_).filter(key.in_(values)).delete(
            synchronize_session=False)
    db.query(main.MediaDeletionJob).filter(main.MediaDeletionJob.reason.in_(
        ("group_erased", "group_photo_replaced", "group_photo_unsaved"))).delete()
    db.query(main.AuditLog).filter_by(action="group_key_unwrap_failed").delete()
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
        assert row.invited_at and row.notified_at
        # Not in it yet, so nothing says from where they may read.
        assert (row.joined_at, row.first_message_id,
                row.first_key_version) == (None, None, None)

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


@pytest.mark.parametrize("name", [
    "GoYo Support", "goyo-team", "The G0YO Official group", "Go\u3164Yo Support",
    "G\u043eYo Chat Support"])
def test_name_that_reads_as_goyos_own_team_is_refused(db, name):
    """An invitation shows the name before anybody has joined."""
    asha = _person(db)
    group = _made_by(db, asha)
    for answer in (_create(asha, name=name), _rename(asha, group, name)):
        assert (answer.status_code, answer.json()["detail"]) == (
            400, main.RESERVED_NAME_COPY)
    assert _create(asha, name="GoYo friends").status_code == 200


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


def test_create_again_after_the_group_was_erased_makes_no_other(db):
    """The answer was lost, they left as its last member, and the phone tried
    once more: that is not a wish for a second group."""
    asha = _person(db)
    ben = _friend(db, asha)
    again = {"client_id": uuid.uuid4().hex}
    ref = _create(asha, [ben], **again).json()["ref"]
    left = client.post(f"/api/connect/groups/{ref}/leave", headers=_headers(asha))
    assert left.status_code == 200
    before = _rows(db)
    refused = _create(asha, [ben], **again)
    assert (refused.status_code, refused.json()) == (
        404, {"detail": "Group not found"})
    assert _rows(db) == before
    # Somebody else's attempt with the same id is their own.
    assert _create(ben, **again).status_code == 200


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
    assert _list(_person(db)) == {"groups": [], "invitations": [], "kept": []}


def test_list_shows_a_group_just_made_and_its_invitation(db):
    asha = _person(db)
    ben = _friend(db, asha)
    made = _create(asha, [ben]).json()
    line = db.query(main.ConnectGroupMessage).filter_by(
        subject_id=asha.id).one()
    assert _list(asha) == {"invitations": [], "kept": [], "groups": [{
        **made, "muted": False, "unread": 0, "last_message": {
            "id": line.id, "kind": "system", "text": "created",
            "encrypted": False, "key_version": None, "mine": True,
            "sender_name": "Asha", "created_at": line.created_at,
            "deleted": False, "hidden": False}}]}
    invited_at = db.query(main.ConnectGroupMember.invited_at).filter_by(
        user_id=ben.id).scalar()
    assert _list(ben) == {"groups": [], "kept": [], "invitations": [{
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
    assert _list(ben) == {"groups": [], "invitations": [], "kept": []}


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
        assert row.pop("notified_at")
        assert row == {
            "group_id": group.id, "user_id": friend.id, "role": "member",
            "status": "invited", "invited_by_id": asha.id, "declines": 0,
            "muted": False, **dict.fromkeys((
                "responded_at", "joined_at", "first_message_id",
                "first_key_version", "last_read_id", "left_at",
                "last_message_id", "last_key_version", "left_name",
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
    # A notice went out today, so none does now.
    answered, notified = _days_ago(9), _days_ago(0, 60)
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
            declines=1, responded_at=_days_ago(30),
            notified_at=_days_ago(0, 60))        # today, so none goes out now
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
        assert _list(person) == {"groups": [], "invitations": [], "kept": []}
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
            assert _list(person) == {"groups": [], "invitations": [], "kept": []}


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
        method, f"/api/connect/groups/{getattr(group, 'ref', group)}/{path}"
        .rstrip("/"),                    # with no path, the group itself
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
    assert row == {**was, "status": "left", "left_at": row["left_at"],
                   "last_message_id": _lines(db, group)[-1][0],
                   "last_key_version": 4, "left_name": "Skye in May"}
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


def test_leave_by_the_last_person_ends_the_group(db, monkeypatch):
    """It is erased with the last copy that anybody kept of it, or by the sweep
    (test_groups_kept.py)."""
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
    assert _list(dee) == {"groups": [], "invitations": [], "kept": []}
    assert _told(_answer(dee, gone, "accept")) == NO_GROUP
    assert ran == []
    for person in (ben, asha):
        assert _told(_in_group(person, "DELETE", gone, "kept")) == DONE

    after = _rows(db)
    assert after[:-1] == before[:-1]
    assert after[-1] == before[-1] + 4           # one group, three invitations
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
                   "left_at": row["left_at"],
                   "last_message_id": _lines(db, group)[-1][0],
                   "last_key_version": 2, "left_name": "Skye in May"}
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
    """But for the chat they kept (test_groups_kept.py), what a former member
    gets is what a made-up group gives them."""
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha)
    group = _group(db, asha)
    for person in (ben, cy):
        _join(db, group, person, role="admin")
    assert _told(_leave(ben, group)) == DONE
    assert _remove(asha, group, cy).status_code == 200
    before = _everything(db)
    for person in (ben, cy):
        told = _list(person)
        assert (told["groups"], told["invitations"]) == ([], [])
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
    groups = dict(db.query(main.ConnectGroup.id, main.ConnectGroup.emptied_at)
                  .filter(main.ConnectGroup.created_by_id.in_(ids)).all())
    rows = db.query(main.ConnectGroupMember.group_id,
                    main.ConnectGroupMember.status,
                    main.ConnectGroupMember.role, main.User.status,
                    main.ConnectGroupMember.last_message_id).join(
        main.User, main.User.id == main.ConnectGroupMember.user_id).filter(
        main.ConnectGroupMember.user_id.in_(ids)).all()
    wrong = [f"{group}: rows of an erased group"
             for group in {row[0] for row in rows} - set(groups)]
    for group, emptied in groups.items():
        inside = [(role, account) for where, status, role, account, _ in rows
                  if (where, status) == (group, "active")]
        if emptied:
            if any(row[0] == group and row[1] in ("active", "invited")
                   for row in rows):
                wrong.append(f"{group}: ended, with somebody in it or invited")
            if not any(row[0] == group and row[4] for row in rows):
                wrong.append(f"{group}: ended, and nobody can read it")
            continue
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
            "forget": lambda: _in_group(who, "DELETE", ref, "kept"),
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
            standing[p.id].last_message_id if act == "forget" else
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
                              "role", "account", "forget"])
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
                   .filter(main.ConnectGroup.ref.in_(versions),
                           main.ConnectGroup.emptied_at.is_(None)).all())
        seen["emptied"] += len(versions) - len(now)
        versions = {ref: v for ref, v in versions.items() if ref in now}
        assert now == versions, (step, act)
    # Or the walk proved nothing.
    for what in [(act, 200) for act in ("create", "invite", "accept", "leave",
                                        "leave to", "remove", "role",
                                        "forget")] + [
            ("leave to", 409), ("role", 409), "emptied"]:
        assert seen[what], (what, seen)


@pg_only
@pytest.mark.parametrize("others", [0, 2])
def test_leave_by_the_last_two_admins_at_once_keeps_one_or_ends_it(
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
            assert _admins(db, group) == set() and _version(db, group) == 3
            assert db.query(main.ConnectGroup.emptied_at).filter_by(
                id=group.id).scalar()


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
    """Either the newcomer is in it and runs it, or the group has ended."""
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
            assert {m.status for m in _members(db, group.id).values()} == {
                "left", "cancelled"}
            assert _list(ben) == {"groups": [], "invitations": [], "kept": []}


@pg_only
def test_leave_remove_and_role_are_the_same_on_postgres(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        test_leave_by_the_only_admin_falls_to_the_longest_standing(db)
        test_leave_naming_somebody_who_cannot_take_over_writes_nothing(db)
        test_leave_with_only_deleted_accounts_left_keeps_the_group(db)
        with monkeypatch.context() as patched:
            test_leave_by_the_last_person_ends_the_group(db, patched)
        test_remove_and_role_find_only_members(db)
        test_role_changes_hands_and_the_key_stays(db)
        test_leave_remove_and_role_in_any_order_never_lose_the_admin(
            db, monkeypatch, 4)


# ── Details, name, photo, mute, close ────────────────────────────────────────

GROUP_KEYS = {"ref", "name", "photo_url", "people", "role"}
DETAIL_KEYS = GROUP_KEYS | {"muted", "muted_until", "created_at", "members",
                            "invited"}


def _details(person, group):
    return _in_group(person, "GET", group, "")


def _seen(person, group):
    """The group as this person's phone is shown it, which never holds an
    address or a birth date."""
    answer = _details(person, group)
    assert answer.status_code == 200, answer.text
    assert "@" not in answer.text and BORN not in answer.text
    return answer.json()


def _rename(person, group, name="Harris in June"):
    return _in_group(person, "PATCH", group, "", name=name)


def _jpeg(shade=90):
    out = io.BytesIO()
    Image.new("RGB", (48, 48), (shade, 120, 60)).save(out, "JPEG")
    return out.getvalue()


def _set_photo(person, group, image=None):
    return client.post(
        f"/api/connect/groups/{getattr(group, 'ref', group)}/photo",
        files={"file": ("p.jpg", image or _jpeg(), "image/jpeg")},
        headers=_headers(person))


def _drop_photo(person, group):
    return _in_group(person, "DELETE", group, "photo")


def _mute(person, group, **body):
    # `body` may be empty, which _in_group would not send at all.
    return client.put(
        f"/api/connect/groups/{getattr(group, 'ref', group)}/mute",
        content=json.dumps(body),
        headers={**_headers(person), "content-type": "application/json"})


def _unmute(person, group):
    return _in_group(person, "DELETE", group, "mute")


def _close(person, group):
    return _in_group(person, "DELETE", group, "")


# What this section adds -> (the call, what social/groups.py calls it).
NEW_ROUTES = {"details": (_details, "read"), "rename": (_rename, "edit_group"),
              "photo": (_set_photo, "edit_group"),
              "drop photo": (_drop_photo, "edit_group"),
              "mute": (_mute, "mute"), "unmute": (_unmute, "mute"),
              "close": (_close, "close")}


@pytest.fixture
def storage(monkeypatch):
    """Uploads kept in memory, and the safety check answered by the test:
    `verdict` is what it says, `meanwhile` is called while it is thinking."""
    kept = SimpleNamespace(files={}, verdict="safe", meanwhile=lambda: None)

    def check(image):
        kept.meanwhile()
        return kept.verdict, None

    monkeypatch.setattr(main, "_put_object", lambda key, data, *rest:
                        kept.files.__setitem__(key, data))
    monkeypatch.setattr(main, "_delete_object_key",
                        lambda key: kept.files.pop(key, None))
    monkeypatch.setattr(main.image_safety, "check", check)
    return kept


def _files_of(url):
    return set(main.media_object_keys(url))


def _photo_of(db, group):
    """(the photo, who set it)"""
    db.rollback()
    return tuple(db.query(main.ConnectGroup.photo_url,
                          main.ConnectGroup.photo_set_by_id)
                 .filter_by(id=group.id).one())


def _give_photo(db, storage, group):
    """Put a photo in place without a request; returns its URL."""
    url = f"/uploads/{uuid.uuid4().hex}.jpg"
    storage.files.update(dict.fromkeys(_files_of(url), b"old"))
    db.query(main.ConnectGroup).filter_by(id=group.id).update(
        {"photo_url": url})
    db.commit()
    return url


def _jobs_for(db, url):
    """Why this file was queued for deletion, once for each time it was."""
    db.rollback()
    return [reason for (reason,) in db.query(main.MediaDeletionJob.reason)
            .filter(main.MediaDeletionJob.all_keys.contains(
                url.split("/")[-1]))]


def test_details_photo_mute_and_close_are_only_for_who_may(db, storage):
    """Nobody outside learns that the group is there, and a member changes
    only what is their own."""
    asha = _person(db)
    member, invited, outsider, left, removed = (_person(db) for _ in range(5))
    group = _group(db, asha, member)
    for person, status in ((invited, "invited"), (left, "left"),
                           (removed, "removed")):
        _join(db, group, person, status=status, role="admin")
    _give_photo(db, storage, group)
    before, files = _everything(db), dict(storage.files)
    for name, (call, action) in NEW_ROUTES.items():
        for person in (invited, outsider, left, removed):
            refused, made_up = call(person, group), call(person, "made-up")
            assert _told(refused) == NO_GROUP, name
            assert refused.content == made_up.content
        may = social_groups.can("member", action)
        assert may == (name in ("details", "mute", "unmute"))
        if not may:
            assert call(member, group).status_code == 403, name
    for method, path in (("GET", ""), ("PATCH", ""), ("DELETE", ""),
                         ("DELETE", "/photo"), ("PUT", "/mute"),
                         ("DELETE", "/mute")):
        assert client.request(method, f"/api/connect/groups/{group.ref}{path}",
                              json={"name": "x"}).status_code == 401
    assert client.post(f"/api/connect/groups/{group.ref}/photo", files={
        "file": ("p.jpg", _jpeg(), "image/jpeg")}).status_code == 401
    assert _everything(db) == before
    assert storage.files == files

    for name, (call, _) in NEW_ROUTES.items():       # closing it is the last
        if name in ("details", "mute", "unmute"):
            assert call(member, group).status_code == 200, name
        assert call(asha, group).status_code == 200, name


def test_details_photo_mute_and_close_for_somebody_restricted(db, storage):
    """They may read, be left in peace, take a photo off and close the group.
    A new name or photo is something they send to other people."""
    asha = _person(db)
    group = _group(db, asha)
    _give_photo(db, storage, group)
    _restrict(db, asha)
    before = _everything(db)
    assert _rename(asha, group).status_code == 403
    assert _set_photo(asha, group).status_code == 403
    assert _everything(db) == before
    for call in (_details, _mute, _unmute, _drop_photo, _close):
        assert call(asha, group).status_code == 200


def test_details_show_an_admin_the_people_and_the_open_invitations(db):
    asha, ben, cy, dee, gone = (
        _person(db, name) for name in ("Asha", "Ben", "Cy", "Dee", "Gone"))
    group = _group(db, asha, ben, cy, dee, gone, photo_url="/uploads/g.jpg")
    _set_member(db, group, dee, role="admin")
    # Dee has been in it longest, and Cy longer than Ben.
    _joined(db, (group, dee), (group, asha), (group, cy), (group, ben),
            (group, gone))
    early, late, lost, no = (
        _person(db, name) for name in ("Early", "Late", "Lost", "No"))
    _invite(db, group, early, asha, "2026-12-01 10:00:00")
    _invite(db, group, late, asha, "2026-12-02 10:00:00")
    _invite(db, group, lost, asha)
    for person, status in ((no, "declined"), (_person(db), "cancelled"),
                           (_person(db), "left"), (_person(db), "removed")):
        _join(db, group, person, status=status)
    for person in (gone, lost):
        _account(db, person, "Deleted")

    told = _seen(asha, group)
    made = db.query(main.ConnectGroup).filter_by(id=group.id).one()
    assert set(told) == DETAIL_KEYS
    members, invited = told.pop("members"), told.pop("invited")
    assert told == {"ref": group.ref, "name": "Skye in May",
                    "photo_url": "/uploads/g.jpg", "people": 4,
                    "role": "admin", "muted": False, "muted_until": None,
                    "created_at": made.created_at}
    assert members == [
        {"public_id": p.handle, "name": p.name, "photo_url": p.photo,
         "role": role, "me": p is asha, "blocked": False}
        for p, role in ((dee, "admin"), (asha, "admin"), (cy, "member"),
                        (ben, "member"))]
    assert invited == [
        {"public_id": p.handle, "name": p.name, "photo_url": p.photo,
         "invited_at": at} for p, at in ((late, "2026-12-02 10:00:00"),
                                         (early, "2026-12-01 10:00:00"))]


def test_details_show_a_member_no_invitations(db):
    """Not even that there are any."""
    asha, ben = _person(db), _person(db, "Ben")
    group = _group(db, asha, ben)
    before = _details(ben, group)
    _invite(db, group, _person(db), asha)
    told = _seen(ben, group)
    assert _details(ben, group).content == before.content
    assert set(told) == DETAIL_KEYS
    assert (told["invited"], told["role"], told["people"]) == ([], "member", 2)
    assert [m["me"] for m in told["members"]] == [False, True]


def test_details_show_a_block_to_the_blocker_alone(db):
    asha, ben, cy = _person(db), _person(db, "Ben"), _person(db, "Cy")
    group = _group(db, asha, ben, cy)
    before = _details(ben, group).content
    _block(db, asha, ben)

    def blocked(person):
        return {m["public_id"] for m in _seen(person, group)["members"]
                if m["blocked"]}

    assert blocked(asha) == {ben.handle}
    assert blocked(ben) == blocked(cy) == set()
    assert _details(ben, group).content == before


def test_details_cost_the_same_for_one_and_for_fifty(db):
    asha = _person(db)
    small, big = _group(db, asha), _group(db, asha)
    _fill(db, big, 29)
    _fill(db, big, 20, status="invited")

    def queries(group):
        main._TOKEN_VERSIONS.clear()     # or the second finds the session known
        return _queries(db, lambda: seen.append(_seen(asha, group)))

    seen = []
    assert queries(small) == queries(big)
    assert [(len(s["members"]), len(s["invited"])) for s in seen] == [
        (1, 0), (30, 20)]


def test_details_cope_with_a_card_that_has_no_handle_yet(db):
    """Giving it one commits, in the middle of building the answer."""
    asha, ben = _person(db), _person(db, "Ben")
    group = _group(db, asha, ben)
    db.query(main.ConnectProfile).filter_by(user_id=ben.id).update(
        {"public_id": None})
    db.commit()
    told = _seen(asha, group)
    assert (told["name"], told["people"]) == ("Skye in May", 2)
    assert all(m["public_id"] for m in told["members"])


def test_details_name_can_be_changed_and_the_group_is_told(db):
    asha, ben = _person(db), _person(db, "Ben")
    group = _group(db, asha, ben)
    _set_member(db, group, ben, role="admin")
    answer = _rename(ben, group, "  Harris \n in June ")
    assert _told(answer) == (200, {
        "ref": group.ref, "name": "Harris in June", "photo_url": None,
        "people": 2, "role": "admin"})
    assert _seen(asha, group)["name"] == "Harris in June"
    assert _events(db, group) == [("renamed", ben.id)]

    def set_by():
        db.rollback()
        return db.query(main.ConnectGroup.name_set_by_id).filter_by(
            id=group.id).scalar()

    assert set_by() == ben.id
    # The same name from somebody else is not theirs to answer for.
    before = _everything(db)
    assert _rename(asha, group, "Harris in  June").json() == answer.json()
    assert _everything(db) == before


def test_details_name_that_cannot_be_shown_is_refused_unquoted(db):
    asha = _person(db)
    group = _group(db, asha)
    before = _everything(db)
    for name in ("", " \u200b ", "x" * 61, "y" * 100_000,
                 "f\u200buck zebra"):
        refused = _rename(asha, group, name)
        assert refused.status_code == 400, name[:20]
        assert "zebra" not in refused.text and "yyy" not in refused.text
    assert _everything(db) == before


def test_photo_is_set_and_the_one_it_replaces_is_deleted_once(db, storage):
    asha, ben = _person(db), _person(db, "Ben")
    group = _group(db, asha, ben)
    _set_member(db, group, ben, role="admin")
    first = _set_photo(asha, group)
    assert first.status_code == 200, first.text
    old = first.json()["photo_url"]
    assert first.json() == {"ref": group.ref, "name": "Skye in May",
                            "photo_url": old, "people": 2, "role": "admin"}
    assert _photo_of(db, group) == (old, asha.id)
    assert set(storage.files) == _files_of(old)
    assert _jobs_for(db, old) == []

    new = _set_photo(ben, group, _jpeg(10)).json()["photo_url"]
    assert new != old
    assert _photo_of(db, group) == (new, ben.id)
    assert _seen(asha, group)["photo_url"] == new
    assert set(storage.files) == _files_of(new)
    assert (len(_jobs_for(db, old)), _jobs_for(db, new)) == (1, [])
    assert _events(db, group) == [("photo", asha.id), ("photo", ben.id)]


def test_photo_can_be_taken_off(db, storage):
    asha = _person(db)
    group = _group(db, asha)
    before = _everything(db)
    nothing = {"ref": group.ref, "name": "Skye in May", "photo_url": None,
               "people": 1, "role": "admin"}
    assert _told(_drop_photo(asha, group)) == (200, nothing)
    assert _everything(db) == before

    url = _set_photo(asha, group).json()["photo_url"]
    for _ in range(2):
        assert _told(_drop_photo(asha, group)) == (200, nothing)
        assert _photo_of(db, group) == (None, None)
        assert storage.files == {}
        assert len(_jobs_for(db, url)) == 1
        assert _events(db, group) == [("photo", asha.id)] * 2


@pytest.mark.parametrize("change", [_set_photo, _drop_photo])
def test_photo_another_row_still_shows_is_kept(db, storage, change):
    asha = _person(db)
    group, other = _group(db, asha), _group(db, asha)
    url = _give_photo(db, storage, group)
    db.query(main.ConnectGroup).filter_by(id=other.id).update(
        {"photo_url": url})
    db.commit()
    assert change(asha, group).status_code == 200
    assert _files_of(url) <= set(storage.files)
    assert _jobs_for(db, url) == []
    # The last one to let go of it is the one that deletes it.
    assert _drop_photo(asha, other).status_code == 200
    assert not _files_of(url) & set(storage.files)
    assert len(_jobs_for(db, url)) == 1


def test_photo_of_a_group_is_not_deleted_by_another_owner(db, storage):
    """Whoever else held the same file and lets go of it."""
    asha = _person(db)
    url = _give_photo(db, storage, _group(db, asha))
    main.release_upload(url)
    assert _files_of(url) <= set(storage.files)
    assert _jobs_for(db, url) == []


@pytest.mark.parametrize("change", ["removed", "demoted", "closed"])
def test_photo_of_somebody_no_longer_an_admin_is_refused_and_deleted(
        db, storage, change):
    """It happens while the picture is being looked at, which is slow: nobody
    else may be kept waiting, and their answer has to be asked for again."""
    asha, ben = _person(db), _person(db, "Ben")
    group = _group(db, asha, ben)
    _set_member(db, group, ben, role="admin")
    old = _give_photo(db, storage, group)
    act = {"removed": lambda: _remove(asha, group, ben),
           "demoted": lambda: _set_role(asha, group, ben, "member"),
           "closed": lambda: _close(asha, group)}[change]
    done = []

    def meanwhile():
        # A real request, which would wait for ever if this one held the lock.
        assert not main._PAIR_LOCK.locked()
        done.append(act().status_code)

    storage.meanwhile = meanwhile
    put, stored = main._put_object, []
    main._put_object = lambda key, *rest: (stored.append(key), put(key, *rest))
    try:
        refused = _set_photo(ben, group)
    finally:
        main._put_object = put
    assert done == [200]
    assert refused.status_code == (403 if change == "demoted" else 404)
    if change != "demoted":
        assert _told(refused) == NO_GROUP
    assert _photo_of(db, group)[0] == old
    assert "photo" not in [what for what, _ in _events(db, group)]
    assert len(stored) == 3
    assert set(storage.files) == _files_of(old)
    assert _jobs_for(db, stored[0]) == ["group_photo_unsaved"]


@pytest.fixture()
def sessions(monkeypatch):
    """The database sessions handed to routes during the test, newest last."""
    given = []

    def get_db():
        for session in main.get_db(None):
            given.append(session)
            yield session

    monkeypatch.setitem(main.app.dependency_overrides, main.get_db, get_db)
    return given


def test_photo_holds_no_connection_while_it_waits(db, storage, sessions,
                                                  monkeypatch):
    """Not while the picture is looked at, nor for the lock everybody shares:
    a few dozen requests waiting with one each would use up all there are, and
    stop the server for everybody."""
    asha = _person(db)
    group = _group(db, asha)
    waited = []
    storage.meanwhile = lambda: waited.append(sessions[-1].in_transaction())
    change = main._set_group_photo

    def about_to_wait(session, *rest):
        waited.append(session.in_transaction())
        return change(session, *rest)

    monkeypatch.setattr(main, "_set_group_photo", about_to_wait)
    assert _set_photo(asha, group).status_code == 200
    assert _drop_photo(asha, group).status_code == 200
    assert waited == [False, False, False]


def test_photo_and_name_changes_share_an_hourly_allowance(db, storage):
    """Each adds a line to everybody's chat, and a photo is checked and stored
    three times over. Taking one off always works."""
    asha, ben = _person(db), _person(db, "Ben")
    group = _group(db, asha, ben)
    _set_member(db, group, ben, role="admin")
    for n in range(29):
        assert _rename(asha, group, f"Skye {n}").status_code == 200
    assert _set_photo(asha, group).status_code == 200
    before = _everything(db)
    files = set(storage.files)
    for refused in (_rename(asha, group, "Skye again"), _set_photo(asha, group)):
        assert refused.status_code == 429
    assert _everything(db) == before and set(storage.files) == files
    assert _rename(ben, group, "Mull").status_code == 200    # their own allowance
    assert _drop_photo(asha, group).status_code == 200


def test_photo_that_could_not_be_saved_leaves_nothing_behind(
        db, storage, monkeypatch):
    asha = _person(db)
    group = _group(db, asha)
    old = _give_photo(db, storage, group)
    before = _everything(db)

    def broken(*args):
        raise RuntimeError("pooler went away")

    with monkeypatch.context() as patched:
        patched.setattr(main, "_group_sizes", broken)
        with pytest.raises(RuntimeError):
            _set_photo(asha, group)
    assert _everything(db) == before
    assert _jobs_for(db, old) == []
    assert set(storage.files) == _files_of(old)


def test_photo_from_somebody_barred_from_adding_photos_is_refused(db, storage):
    """They are told they cannot add photos, so not here either. Taking one off
    stays open."""
    asha = _person(db)
    group = _group(db, asha)
    assert _set_photo(asha, group).status_code == 200
    db.add(main.ModerationAction(subject_email=asha.email,
                                 kind="photos_restricted",
                                 created_at=main._now_str()))
    db.commit()
    before = _everything(db)
    refused = _set_photo(asha, group)
    assert _told(refused) == (403, {"detail": main._PHOTOS_RESTRICTED_COPY})
    assert _everything(db) == before
    assert client.delete(f"/api/connect/groups/{group.ref}/photo",
                         headers=_headers(asha)).status_code == 200


def test_photo_is_checked_like_a_profile_photo(db, storage):
    """Refused in the same words when it is unsafe and when the check is
    unsure; let through when the check could not run."""
    asha = _person(db)
    group = _group(db, asha)
    before = _everything(db)
    for verdict, detail in (("rejected", main.PHOTO_REFUSED),
                            ("uncertain", main.PHOTO_UNCONFIRMED)):
        storage.verdict = verdict
        refused = _set_photo(asha, group)
        assert _told(refused) == (400, {"detail": detail})
        profile = client.post(
            "/api/app/user/profile-image", data={"email": asha.email},
            files={"file": ("p.jpg", _jpeg(), "image/jpeg")},
            headers=_headers(asha))
        assert _told(profile) == _told(refused)
    assert _set_photo(asha, group, b"not a picture at all").status_code == 400
    assert _everything(db) == before
    assert storage.files == {}
    storage.verdict = "unchecked"
    assert _set_photo(asha, group).status_code == 200


def test_mute_lasts_for_the_hours_asked_and_is_the_callers_alone(db):
    asha, ben = _person(db), _person(db, "Ben")
    group = _group(db, asha, ben)
    assert _told(_mute(ben, group)) == (200, {"ref": group.ref, "until": None})
    assert _seen(ben, group)["muted"] and _listed(ben)["muted"]
    assert _seen(ben, group)["muted_until"] is None
    assert not _seen(asha, group)["muted"]

    for hours in (0.5, 8, 24 * 365):
        answer = _mute(ben, group, hours=hours)
        until = answer.json()["until"]
        assert _told(answer) == (200, {"ref": group.ref, "until": until})
        assert "T" in until
        assert abs(datetime.fromisoformat(until) - datetime.now()
                   - timedelta(hours=hours)) < timedelta(minutes=1)
        told = _seen(ben, group)
        assert (told["muted"], told["muted_until"]) == (True, until)

    # Once it has run out there is nothing left to show.
    _set_member(db, group, ben,
                muted_until=(datetime.now() - timedelta(minutes=1)).isoformat())
    told = _seen(ben, group)
    assert (told["muted"], told["muted_until"]) == (False, None)
    assert not _listed(ben)["muted"]

    _mute(ben, group)
    for _ in range(2):
        assert _told(_unmute(ben, group)) == (
            200, {"ref": group.ref, "until": None})
        row = _standing(db, group, ben)
        assert (row["muted"], row["muted_until"]) == (False, None)
    assert _lines(db, group) == []


def test_mute_refuses_a_time_that_is_not_one(db):
    asha = _person(db)
    group = _group(db, asha)
    before = _everything(db)
    for hours in (0, -1, -0.0, float("nan"), float("inf"), float("-inf"),
                  1e8, 1e300, "soon", [1]):
        assert _mute(asha, group, hours=hours).status_code == 422, hours
    assert _everything(db) == before


def test_close_hides_the_group_from_everybody(db, storage):
    """Its people get what a made-up group gives them, by every route."""
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    client_id = uuid.uuid4().hex
    ref = _create(asha, [ben, cy], client_id=client_id).json()["ref"]
    group = SimpleNamespace(ref=ref, id=db.query(
        main.ConnectGroup.id).filter_by(ref=ref).scalar())
    assert _answer(ben, group, "accept").status_code == 200
    url = _set_photo(asha, group).json()["photo_url"]
    before = _everything(db)
    assert _told(_close(asha, group)) == DONE
    # Everything but the group's own row is as it was.
    after = _everything(db)
    assert after[:-1] == before[:-1]
    assert _photo_of(db, group) == (url, asha.id)
    assert set(storage.files) == _files_of(url)

    old_routes = [
        lambda who, where: _send_invites(who, where, [asha]),
        lambda who, where: _cancel(who, where, cy),
        lambda who, where: _answer(who, where, "accept"),
        lambda who, where: _answer(who, where, "decline"),
        lambda who, where: _leave(who, where),
        lambda who, where: _remove(who, where, ben),
        lambda who, where: _set_role(who, where, ben, "admin")]
    for person in (asha, ben, cy):
        assert _list(person) == {"groups": [], "invitations": [], "kept": []}
        for call in old_routes + [call for call, _ in NEW_ROUTES.values()]:
            refused, made_up = call(person, group), call(person, "made-up")
            assert _told(refused) == NO_GROUP
            assert refused.content == made_up.content
    assert _told(_create(asha, [ben, cy], client_id=client_id)) == NO_GROUP
    assert _everything(db) == after


@pg_only
def test_close_racing_a_new_name_never_renames_a_closed_group(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha, ben = _person(db), _person(db, "Ben")

        def two_admins():
            group = _group(db, asha, ben)
            _set_member(db, group, ben, role="admin")
            return group

        def name_now(group):
            db.rollback()
            return db.query(main.ConnectGroup.name).filter_by(
                id=group.id).scalar()

        def close(session):
            main._lock_group(session, group.id).closed_at = main._now_str()

        group = two_admins()
        assert _told(_overtaken_by(
            PG, close, lambda: _rename(ben, group))) == NO_GROUP
        assert (name_now(group), _lines(db, group)) == ("Skye in May", [])

        # And at the same moment, where either may be first.
        group = two_admins()
        renamed, closed = _together(
            monkeypatch, lambda: _rename(ben, group),
            lambda: _close(asha, group), at="_group_for")
        assert _told(closed) == DONE
        assert renamed.status_code in (200, 404)
        won = renamed.status_code == 200
        assert name_now(group) == ("Harris in June" if won else "Skye in May")
        assert _events(db, group) == ([("renamed", ben.id)] if won else [])
        assert _told(_rename(ben, group)) == NO_GROUP


@pg_only
def test_photo_by_two_admins_at_once_keeps_one_file(PG, monkeypatch, storage):
    """Each has to let go of what is really there when its turn comes, or the
    loser's file would stay with nothing pointing at it."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha, ben = _person(db), _person(db, "Ben")
        group = _group(db, asha, ben)
        _set_member(db, group, ben, role="admin")
        old = _give_photo(db, storage, group)
        answers = _together(
            monkeypatch, lambda: _set_photo(asha, group),
            lambda: _set_photo(ben, group), at="_group_for")
        assert [a.status_code for a in answers] == [200, 200]
        shown, _ = _photo_of(db, group)
        (lost,) = {a.json()["photo_url"] for a in answers} - {shown}
        assert set(storage.files) == _files_of(shown)
        assert [len(_jobs_for(db, u)) for u in (old, lost, shown)] == [1, 1, 0]


@pg_only
def test_details_photo_mute_and_close_are_the_same_on_postgres(
        PG, monkeypatch, storage):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        test_details_show_an_admin_the_people_and_the_open_invitations(db)
        test_details_show_a_block_to_the_blocker_alone(db)
        test_details_cope_with_a_card_that_has_no_handle_yet(db)
        test_details_name_can_be_changed_and_the_group_is_told(db)
        test_photo_is_set_and_the_one_it_replaces_is_deleted_once(db, storage)
        test_mute_lasts_for_the_hours_asked_and_is_the_callers_alone(db)
        test_mute_refuses_a_time_that_is_not_one(db)
        storage.files.clear()
        test_close_hides_the_group_from_everybody(db, storage)
        for change in ("removed", "demoted", "closed"):
            storage.files.clear()
            test_photo_of_somebody_no_longer_an_admin_is_refused_and_deleted(
                db, storage, change)


# ── Keys ─────────────────────────────────────────────────────────────────────
NO_KEYS = (500, {"detail": "Encryption keys are unavailable"})


def _key_report(group, version):
    """How main._audit is told that this version's key will not open."""
    return (("system", "group_key_unwrap_failed"), {
        "target": None, "detail": f"group {group.id} version {version}",
        "ip": None, "severity": "critical"})


def _ask_key(person, group):
    return _in_group(person, "POST", group, "key")


def _keys(person, group):
    """(current version, {version: key}) as this person's phone is told it."""
    answer = _ask_key(person, group)
    assert answer.status_code == 200, answer.text
    told = answer.json()
    assert set(told) == {"version", "keys"}
    return told["version"], told["keys"]


def _made_by(db, admin, *friends):
    """A group made and joined over the API, so everybody has the first key
    version the server gave them."""
    ref = _create(admin, friends).json()["ref"]
    group = SimpleNamespace(ref=ref, id=db.query(
        main.ConnectGroup.id).filter_by(ref=ref).scalar())
    for friend in friends:
        assert _answer(friend, group, "accept").status_code == 200
    return group


def _stored(db, group):
    """{version: the wrapped key in the database}"""
    db.rollback()
    row = main.ConnectGroupKey
    return dict(db.query(row.version, row.wrapped_key)
                .filter_by(group_id=group.id).all())


def _seal(key, words):
    """A message sealed as the app seals one (connect_crypto.dart)."""
    nonce = os.urandom(12)
    sealed = ChaCha20Poly1305(main.key_service.unb64(key)).encrypt(
        nonce, words.encode(), None)
    return main.key_service.b64(
        bytes([12]) + nonce + bytes([16]) + sealed[-16:] + sealed[:-16])


def _opened(key, sealed):
    return main.key_service.open_message(main.key_service.unb64(key), sealed)


def test_key_is_the_same_for_two_members_and_opens_what_the_other_sealed(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group, other = _made_by(db, asha, ben), _made_by(db, asha, ben)
    assert _stored(db, group) == {}              # none until somebody asks
    version, keys = _keys(asha, group)
    assert (version, set(keys)) == (1, {"1"})
    assert _keys(ben, group) == (version, keys) == _keys(asha, group)
    assert len(main.key_service.unb64(keys["1"])) == 32
    sealed = _seal(keys["1"], "the ferry at nine?")
    assert _opened(_keys(ben, group)[1]["1"], sealed) == "the ferry at nine?"
    # Another group of the same people has a key of its own.
    assert _opened(_keys(ben, other)[1]["1"], sealed) is None


def test_key_is_never_stored_or_logged_as_it_is(db, monkeypatch, caplog, capfd):
    noted = []
    monkeypatch.setattr(main, "_audit", lambda *a, **k: noted.append((a, k)))
    caplog.set_level("DEBUG")
    asha = _person(db)
    group = _made_by(db, asha)
    key = _keys(asha, group)[1]["1"]
    raw = main.key_service.unb64(key)
    (wrapped,) = _stored(db, group).values()
    assert key not in wrapped
    assert raw not in main.key_service.unb64(wrapped)
    said = caplog.text + "".join(capfd.readouterr()) + repr(noted)
    assert key not in said and raw.hex() not in said


def test_key_of_a_version_from_before_a_newcomer_joined_is_not_theirs(db):
    asha = _person(db)
    ben, cy, dee = (_friend(db, asha, n) for n in ("Ben", "Cy", "Dee"))
    group = _made_by(db, asha, ben, cy)
    _, old = _keys(asha, group)
    assert _remove(asha, group, cy).status_code == 200
    _keys(asha, group)
    _send_invites(asha, group, [dee])
    assert _answer(dee, group, "accept").status_code == 200
    version, keys = _keys(dee, group)
    assert (version, set(keys)) == (2, {"2"})
    assert _keys(asha, group) == _keys(ben, group) == (2, {**old, **keys})
    assert old["1"] != keys["2"]


def test_key_changes_when_somebody_is_removed(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    _, held = _keys(ben, group)
    assert _remove(asha, group, ben).status_code == 200
    version, keys = _keys(cy, group)
    assert (version, set(keys)) == (2, {"1", "2"})
    assert _keys(ben, group) == (1, held)        # for what he kept, no more
    assert keys["1"] == held["1"]                # what was said stays readable
    assert _opened(held["1"], _seal(keys["2"], "about Ben")) is None


def test_key_of_a_version_nobody_asked_for_is_absent(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    _, first = _keys(asha, group)
    _remove(asha, group, ben)
    _remove(asha, group, cy)
    version, keys = _keys(asha, group)
    assert (version, set(keys)) == (3, {"1", "3"})
    assert keys["1"] == first["1"]
    assert set(_stored(db, group)) == {1, 3}


def test_key_for_somebody_who_came_back_starts_at_their_return(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    _keys(ben, group)
    _leave(ben, group)
    _keys(asha, group)                           # version 2, while he is away
    _remove(asha, group, cy)
    _send_invites(asha, group, [ben])
    assert set(_keys(ben, group)[1]) == {"1"}    # of his earlier time
    assert _answer(ben, group, "accept").status_code == 200
    version, keys = _keys(ben, group)
    assert (version, set(keys)) == (3, {"3"})
    assert set(_keys(asha, group)[1]) == {"1", "2", "3"}


def test_key_with_no_joining_version_on_record_is_the_current_one_alone(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    _keys(asha, group)
    _remove(asha, group, ben)
    _set_member(db, group, asha, first_key_version=None)
    version, keys = _keys(asha, group)
    assert (version, set(keys)) == (2, {"2"})


def test_key_is_for_members_and_nobody_else_learns_of_the_group(db):
    asha = _person(db)
    invited, outsider, left, removed = (_person(db) for _ in range(4))
    group, closed = _group(db, asha), _group(db, asha)
    for person, status in ((invited, "invited"), (left, "left"),
                           (removed, "removed")):
        _join(db, group, person, status=status, role="admin")
    assert _close(asha, closed).status_code == 200
    before = _rows(db), _everything(db)
    for person, where in ((invited, group), (outsider, group), (left, group),
                          (removed, group), (asha, closed)):
        refused, made_up = _ask_key(person, where), _ask_key(person, "made-up")
        assert _told(refused) == NO_GROUP
        assert refused.content == made_up.content
    assert client.post(
        f"/api/connect/groups/{group.ref}/key").status_code == 401
    assert (_rows(db), _everything(db)) == before


def test_key_is_given_to_somebody_restricted_who_may_still_read(db):
    asha = _person(db)
    group = _made_by(db, asha)
    _restrict(db, asha)
    version, keys = _keys(asha, group)           # even the first one
    assert (version, set(keys)) == (1, {"1"})


def test_key_of_an_older_version_that_will_not_open_is_left_out(
        db, monkeypatch):
    """What was sealed with it cannot be read, but people can go on talking.
    It is still reported, and its row left alone."""
    noted = []
    monkeypatch.setattr(main, "_audit", lambda *a, **k: noted.append((a, k)))
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    _keys(asha, group)
    _remove(asha, group, ben)
    _, told = _keys(asha, group)
    db.query(main.ConnectGroupKey).filter_by(
        group_id=group.id, version=1).update({"wrapped_key": "junk"})
    db.commit()
    noted.clear()
    before = _stored(db, group)
    assert _keys(asha, group) == (2, {"2": told["2"]})
    assert _stored(db, group) == before
    assert noted == [_key_report(group, 1)]


def test_key_that_will_not_open_is_refused_as_in_a_one_to_one_chat(
        db, monkeypatch):
    """Loudly, and the row left alone: a new key in its place would make every
    message sealed with the old one unreadable for good."""
    broken = 2                           # the group's current version
    noted = []
    monkeypatch.setattr(main, "_audit", lambda *a, **k: noted.append((a, k)))
    asha = _person(db)
    ben = _friend(db, asha)
    match = db.query(main.ConnectMatch.id).filter(
        main.ConnectMatch.user_a == min(asha.email, ben.email)).scalar()

    def chat_key():
        return client.post(f"/api/connect/chat/{match}/key",
                           json={"email": asha.email}, headers=_headers(asha))

    assert chat_key().status_code == 200
    db.query(main.ChatKey).filter_by(user_email=asha.email).update(
        {"wrapped_key": "junk"})
    db.commit()
    group = _made_by(db, asha, ben)
    _keys(asha, group)
    _remove(asha, group, ben)
    _keys(asha, group)
    db.query(main.ConnectGroupKey).filter_by(
        group_id=group.id, version=broken).update({"wrapped_key": "junk"})
    db.commit()
    noted.clear()
    before = _stored(db, group)
    one_to_one, answer = chat_key(), _ask_key(asha, group)
    assert _told(answer) == _told(one_to_one) == NO_KEYS
    assert _stored(db, group) == before
    (chat, ours) = noted
    assert chat[0] == ("system", "chat_key_unwrap_failed")
    assert ours == _key_report(group, broken)


def _break_key(db, group, *versions):
    """Store something that will not open in place of these versions' keys."""
    db.query(main.ConnectGroupKey).filter(
        main.ConnectGroupKey.group_id == group.id,
        main.ConnectGroupKey.version.in_(versions)).update(
            {"wrapped_key": "junk"}, synchronize_session=False)
    db.commit()


def test_key_that_will_not_open_is_reported_with_no_connection_in_hand(
        db, sessions, monkeypatch):
    """The report opens a session of its own. A few of these at once, each
    holding a connection while it asked for another, would use up all there are
    and stop the server; and with the group's lock held, the group with it."""
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    _keys(asha, group)
    busy, took, lock = [], [], main._lock_group
    monkeypatch.setattr(main, "_audit", lambda *a, **k: busy.append(
        sessions[-1].in_transaction()))
    monkeypatch.setattr(main, "_lock_group",
                        lambda *a: (took.append(a), lock(*a))[1])

    def ask():
        """The answer, and whether the lock was taken for it."""
        main._AUDIT_SEEN.clear()
        took.clear()
        return _ask_key(asha, group), bool(took)

    # The current key, read without the lock.
    _break_key(db, group, 1)
    answer, locked = ask()
    assert (_told(answer), locked, busy) == (NO_KEYS, False, [False])
    # Saved by somebody else between the first look and the lock.
    read, looks = main._group_keys, []

    def not_yet(*args):
        looks.append(args)
        return {} if len(looks) == 1 else read(*args)

    with monkeypatch.context() as late:
        late.setattr(main, "_group_keys", not_yet)
        answer, locked = ask()
    assert (_told(answer), locked, busy) == (NO_KEYS, True, [False] * 2)
    # An older one, as the current one is being made.
    _remove(asha, group, ben)
    answer, locked = ask()
    assert (answer.status_code, set(answer.json()["keys"])) == (200, {"2"})
    assert (locked, busy) == (True, [False] * 3)


def test_key_that_will_not_open_is_reported_once_a_minute(db):
    """Every phone in the group asks for the keys, and each report is an email
    out of the few that critical ones share."""
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group, other = _made_by(db, asha, ben, cy), _made_by(db, asha, ben)

    def reported(which):
        db.rollback()
        return sorted(row.detail for row in db.query(main.AuditLog).filter_by(
            action="group_key_unwrap_failed").filter(
                main.AuditLog.detail.like(f"group {which.id} version %")))

    _keys(asha, group)
    _remove(asha, group, ben)
    _keys(asha, group)
    _remove(asha, group, cy)
    _keys(asha, other)
    current = _keys(asha, group)[1]["3"]
    _break_key(db, group, 1, 2)
    _break_key(db, other, 1)
    for _ in range(10):
        assert _keys(asha, group) == (3, {"3": current})
    both = [f"group {group.id} version {v}" for v in (1, 2)]
    assert reported(group) == both
    for _ in range(10):
        assert _told(_ask_key(asha, other)) == NO_KEYS
    assert reported(other) == [f"group {other.id} version 1"]
    # One more version going bad is news.
    _break_key(db, group, 3)
    assert _told(_ask_key(asha, group)) == NO_KEYS
    assert reported(group) == both + [f"group {group.id} version 3"]


def test_key_is_there_again_once_the_servers_secret_is_put_right(
        db, monkeypatch):
    monkeypatch.setattr(main, "_audit", lambda *a, **k: None)
    asha = _person(db)
    group = _made_by(db, asha)
    told, before = _keys(asha, group), _stored(db, group)
    with monkeypatch.context() as wrong:
        wrong.setattr(main.key_service, "WRAP_SECRET", "another")
        assert _told(_ask_key(asha, group)) == NO_KEYS
    assert _stored(db, group) == before
    assert _keys(asha, group) == told


def test_key_that_exists_is_given_without_taking_the_groups_lock(
        db, monkeypatch):
    asha = _person(db)
    group = _made_by(db, asha)
    told, took = _keys(asha, group), []
    lock = main._lock_group
    monkeypatch.setattr(main, "_lock_group",
                        lambda *a: (took.append(a), lock(*a))[1])
    assert _keys(asha, group) == told
    assert took == []
    db.query(main.ConnectGroup).filter_by(id=group.id).update(
        {"key_version": 2})
    db.commit()
    _keys(asha, group)
    assert len(took) == 1                        # and only then


def test_key_costs_the_same_for_one_version_and_for_thirty(db):
    asha = _person(db)
    group = _made_by(db, asha)
    _keys(asha, group)
    one = _queries(db, lambda: _keys(asha, group))
    db.add_all(main.ConnectGroupKey(
        group_id=group.id, version=v, created_at=main._now_str(),
        wrapped_key=main.key_service.wrap_group_key(
            group.id, v, main.key_service.new_key())) for v in range(2, 31))
    db.query(main.ConnectGroup).filter_by(id=group.id).update(
        {"key_version": 30})
    db.commit()
    assert _queries(db, lambda: _keys(asha, group)) == one
    assert list(_keys(asha, group)[1]) == [str(v) for v in range(1, 31)]


def test_key_for_the_servers_own_use_is_the_same_one_or_none(db):
    asha = _person(db)
    group = _made_by(db, asha)
    assert main._group_key(db, group, 1) is None
    assert _stored(db, group) == {}              # it never makes one
    key = _keys(asha, group)[1]["1"]
    assert main._group_key(db, group, 1) == main.key_service.unb64(key)
    assert main._group_key(db, group, 2) is None
    db.query(main.ConnectGroupKey).filter_by(group_id=group.id).update(
        {"wrapped_key": "junk"})
    db.commit()
    assert main._group_key(db, group, 1) is None


def test_key_that_another_request_made_first_is_the_one_given(db, monkeypatch):
    """SQLite has no row lock, so there the unique rule settles it."""
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    new_key, first = main.key_service.new_key, []

    def overtaken():
        monkeypatch.setattr(main.key_service, "new_key", new_key)
        first.append(_keys(ben, group))
        return new_key()

    monkeypatch.setattr(main.key_service, "new_key", overtaken)
    assert _keys(asha, group) == first[0]
    assert len(_stored(db, group)) == 1


def test_key_asked_for_as_they_are_removed_never_includes_the_next_one(
        db, monkeypatch):
    """They were in the group when asked about, and by the time the keys are
    read the others have moved on to the next."""
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    held, read = _keys(ben, group), main._group_keys

    def overtaken(*args):
        monkeypatch.setattr(main, "_group_keys", read)
        assert _remove(asha, group, ben).status_code == 200
        assert _keys(asha, group)[0] == 2
        return read(*args)

    monkeypatch.setattr(main, "_group_keys", overtaken)
    assert _keys(ben, group) == held


def test_key_asked_for_as_they_join_never_includes_an_earlier_one(db):
    """The group is read first and their membership second. If somebody is
    removed and they join in between, the version read is older than theirs."""
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, cy)
    _, old = _keys(asha, group)
    _send_invites(asha, group, [ben])
    waiting = [True]

    def overtaken(conn, cursor, statement, *rest):
        if waiting and "FROM connect_group_members" in statement:
            waiting.clear()
            assert _remove(asha, group, cy).status_code == 200
            assert _answer(ben, group, "accept").status_code == 200

    event.listen(db.get_bind(), "before_cursor_execute", overtaken)
    try:
        version, keys = _keys(ben, group)
    finally:
        event.remove(db.get_bind(), "before_cursor_execute", overtaken)
    assert not waiting
    assert (version, set(keys)) == (2, {"2"})
    assert old["1"] not in keys.values()


@pg_only
def test_key_asked_for_first_by_two_at_once_is_one_key(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben = _friend(db, asha)
        group = _made_by(db, asha, ben)
        answers = _together(monkeypatch, lambda: _ask_key(asha, group),
                            lambda: _ask_key(ben, group), at="_group_keys")
        assert [a.status_code for a in answers] == [200, 200], answers
        assert answers[0].content == answers[1].content
        assert set(_stored(db, group)) == {1}


@pg_only
def test_key_that_exists_does_not_wait_for_the_groups_lock(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db, PG() as holding, ThreadPoolExecutor(1) as pool:
        asha = _person(db)
        group = _made_by(db, asha)
        told = _keys(asha, group)
        main._lock_group(holding, group.id)
        try:
            assert pool.submit(_keys, asha, group).result(20) == told
        finally:
            holding.rollback()


@pg_only
def test_key_asked_for_first_while_being_removed_is_never_the_next_one(
        PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben = _friend(db, asha)
        group = _made_by(db, asha, ben)

        def remove(session):
            main._end_membership(
                session, main._lock_group(session, group.id),
                session.query(main.ConnectGroupMember).filter_by(
                    group_id=group.id, user_id=ben.id).one(), "removed")

        # He kept the chat, whose key nobody ever asked for.
        assert _told(_overtaken_by(PG, remove, lambda: _ask_key(ben, group))
                     ) == (200, {"version": 1, "keys": {}})
        assert _stored(db, group) == {}

        # And at the same moment, where either may be first.
        group = _made_by(db, asha, ben)
        asked, removed = _together(
            monkeypatch, lambda: _ask_key(ben, group),
            lambda: _remove(asha, group, ben), at="_group_for")
        assert removed.status_code == 200
        version, keys = _keys(asha, group)
        assert version == 2
        assert _told(asked) == (200, {"version": 1, "keys": {
            v: key for v, key in keys.items() if v == "1"}})


@pg_only
def test_key_answers_are_the_same_on_postgres(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        test_key_is_the_same_for_two_members_and_opens_what_the_other_sealed(db)
        test_key_of_a_version_from_before_a_newcomer_joined_is_not_theirs(db)
        test_key_changes_when_somebody_is_removed(db)
        test_key_of_a_version_nobody_asked_for_is_absent(db)
        test_key_for_somebody_who_came_back_starts_at_their_return(db)
        test_key_with_no_joining_version_on_record_is_the_current_one_alone(db)
        test_key_is_for_members_and_nobody_else_learns_of_the_group(db)
        test_key_for_the_servers_own_use_is_the_same_one_or_none(db)


# ── Messages: sending ────────────────────────────────────────────────────────
KEY_CHANGED = (409, {"detail": {"code": "key_changed"}})
TOO_MANY = (429, {"detail": "Too many requests — try again in a few minutes"})


def _refused(detail):
    return 400, {"detail": detail}


NOT_HERE = _refused("Replying to a message that is not here")
UNREADABLE = _refused("This message can't be read. Please send it again.")
TOO_LONG = _refused("Message too long (2000 chars max)")
RUDE = _refused("Message contains inappropriate language")
EMPTY = _refused("Message is empty")


def _send(person, group, sealed, version=1, **body):
    """The answer to this person sending text already sealed."""
    return _in_group(person, "POST", group, "messages", **{**dict(
        text=sealed, encrypted=True, key_version=version,
        client_id=uuid.uuid4().hex), **body})


def _talk(person, group, words="the ferry at nine?", **body):
    """...and sending words as the app does, with the newest key it is given."""
    version, keys = _keys(person, group)
    return _send(person, group, _seal(keys[str(version)], words), version,
                 **body)


def _sent(answer):
    """The message a phone was told it sent."""
    assert answer.status_code == 200, answer.text
    assert "@" not in answer.text and BORN not in answer.text
    return answer.json()


def _said(db, group):
    """The rows of what people sent, oldest first."""
    db.rollback()
    return (db.query(main.ConnectGroupMessage)
              .filter_by(group_id=group.id, kind="text")
              .order_by(main.ConnectGroupMessage.id).populate_existing().all())


def _just_before_the_lock(monkeypatch, happens):
    """Do this once, when the next message has been judged and not yet saved."""
    people = main._people

    def first(*args):
        monkeypatch.setattr(main, "_people", people)
        happens()
        return people(*args)

    monkeypatch.setattr(main, "_people", first)


def test_send_reaches_the_group_sealed(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    key, ours = _keys(asha, group)[1]["1"], uuid.uuid4().hex
    sealed = _seal(key, "the ferry at nine?")
    told = _sent(_send(asha, group, sealed, client_id=ours))
    (row,) = _said(db, group)
    assert told == {
        "id": row.id, "kind": "text", "mine": True,
        "sender": {"public_id": asha.handle, "name": "Asha",
                   "photo_url": asha.photo},
        "subject": None, "text": sealed, "encrypted": True, "key_version": 1,
        "client_id": ours, "reply_to_id": None, "created_at": row.created_at,
        "edited_at": None, "deleted": False, "hidden": False, "likes": 0,
        "liked": False}
    assert (row.sender_id, row.subject_id, row.text, row.encrypted,
            row.key_version, row.client_id) == (
        asha.id, None, sealed, True, 1, ours)
    seen = _listed(ben)
    assert (seen["unread"], seen["last_message"]["id"]) == (1, row.id)
    assert _opened(_keys(ben, group)[1]["1"],
                   seen["last_message"]["text"]) == "the ferry at nine?"
    assert _listed(asha)["unread"] == 0


def test_send_is_for_members_and_nobody_else_learns_of_the_group(db):
    asha = _person(db)
    invited, outsider, declined, left, removed = (_person(db) for _ in range(5))
    group, closed = _made_by(db, asha), _made_by(db, asha)
    key = _keys(asha, group)[1]["1"]
    old = _keys(asha, closed)[1]["1"]
    for person, status in ((invited, "invited"), (declined, "declined"),
                           (left, "left"), (removed, "removed")):
        _join(db, group, person, status=status, role="admin")
    assert _close(asha, closed).status_code == 200
    before = _rows(db), _everything(db)
    for person, where, sealed in (
            *((p, group, _seal(key, "hello"))
              for p in (invited, outsider, declined, left, removed)),
            (asha, closed, _seal(old, "hello")),
            # Nor by what is wrong with the message.
            (outsider, group, "junk")):
        refused = _send(person, where, sealed)
        made_up = _send(person, "made-up", sealed)
        assert _told(refused) == NO_GROUP
        assert refused.content == made_up.content
    assert client.post(f"/api/connect/groups/{group.ref}/messages",
                       json={}).status_code == 401
    assert (_rows(db), _everything(db)) == before


def test_send_is_closed_to_somebody_restricted(db):
    asha = _person(db)
    group = _made_by(db, asha)
    _keys(asha, group)
    _restrict(db, asha)
    assert _told(_talk(asha, group)) == (403, {"detail": main._RESTRICTED_COPY})
    assert _said(db, group) == []


def test_send_takes_only_sealed_messages(db):
    asha = _person(db)
    group = _made_by(db, asha)
    sealed = _seal(_keys(asha, group)[1]["1"], "hello")
    for text_, sealed_or_not in (("hello", False), (sealed, False)):
        answer = _send(asha, group, text_, encrypted=sealed_or_not)
        assert _told(answer) == _refused("Message must be encrypted")
    for blank in ("", " \n "):
        assert _told(_send(asha, group, blank)) == EMPTY
    assert _said(db, group) == []


def test_send_again_with_the_same_id_answers_with_the_same_message(db):
    """The first answer never reached the phone. Asking again writes nothing
    and is answered even when the minute's messages are used up."""
    asha = _person(db)
    ben = _friend(db, asha)
    group, other = _made_by(db, asha, ben), _made_by(db, asha, ben)
    key, again = _keys(asha, group)[1]["1"], {"client_id": uuid.uuid4().hex}
    first = _talk(asha, group, **again)
    for _ in range(29):
        _sent(_send(asha, group, _seal(key, "hello")))
    assert _told(_send(asha, group, _seal(key, "hello"))) == TOO_MANY
    before = _everything(db)
    # A phone may well seal it afresh, or with a key that is new by now.
    for retry in (_send(asha, group, _seal(key, "hello"), **again),
                  _send(asha, group, "junk", version=9, **again)):
        assert (retry.status_code, retry.content) == (200, first.content)
    assert _everything(db) == before
    # The id is that person's own, and only in that group.
    assert _sent(_talk(ben, group, **again))["id"] != first.json()["id"]
    main._RATE_STORES["group_message"].clear()
    assert _sent(_talk(asha, other, **again))["id"] != first.json()["id"]


def test_send_again_tells_how_the_message_is_now(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group, again = _made_by(db, asha, ben), {"client_id": uuid.uuid4().hex}
    first = _sent(_talk(asha, group, **again))
    db.add(main.ConnectGroupMessageLike(message_id=first["id"], user_id=ben.id))
    row = db.query(main.ConnectGroupMessage).filter_by(id=first["id"])
    row.update({"text": "bmV3", "edited_at": "2026-12-01 10:00:00"})
    db.commit()
    assert _sent(_talk(asha, group, **again)) == {
        **first, "text": "bmV3", "edited_at": "2026-12-01 10:00:00", "likes": 1}
    row.update({"deleted_at": "2026-12-01 10:01:00"})
    db.commit()
    told = _sent(_talk(asha, group, **again))
    assert (told["id"], told["deleted"], told["text"], told["encrypted"],
            told["key_version"]) == (first["id"], True, None, False, None)
    assert len(_said(db, group)) == 1


def test_send_needs_the_phones_own_id_for_the_message(db):
    asha = _person(db)
    group = _made_by(db, asha)
    for bad in (None, "", "short", "x" * 65, "has spaces in it", "émile-émile"):
        answer = _talk(asha, group, client_id=bad)
        assert _told(answer) == _refused("Invalid request key")
    missing = _in_group(asha, "POST", group, "messages", text="hello")
    assert _told(missing) == _refused("Invalid request key")
    assert _said(db, group) == []


def test_send_refuses_rude_words_though_they_are_sealed(db, monkeypatch):
    asha = _person(db)
    group = _made_by(db, asha)
    _keys(asha, group)
    took, lock = [], main._lock_group
    monkeypatch.setattr(main, "_lock_group",
                        lambda *a: (took.append(a), lock(*a))[1])
    for rude in ("well, shit", "SH1T!", "sh\u200dit", "s\u200ch\u200ci\u200ct",
                 "sh\u00adit", "sh\u2060it",
                 "sh\x1cit", "sh\x1fit", "sh\x85it", "sh\u2065it"):
        assert _told(_talk(asha, group, rude)) == RUDE, ascii(rude)
    assert _said(db, group) == [] and took == []
    # The joiners that a spelling needs are no reason to refuse.
    family = "\U0001f468\u200d\U0001f469\u200d\U0001f467"
    for fine in (family, "\u0d05\u0d35\u0d28\u0d4d\u200d"):
        _sent(_talk(asha, group, fine))
    assert len(took) == 2


def test_send_refuses_what_nobody_in_the_group_could_read(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group, other = _made_by(db, asha, ben), _made_by(db, asha, ben)
    old = _keys(asha, group)[1]["1"]
    _remove(asha, group, ben)
    version, keys = _keys(asha, group)
    another = _keys(asha, other)[1]["1"]
    good = _seal(keys["2"], "hello")
    broken = ("A" if good[40] != "A" else "B").join((good[:40], good[41:]))
    for junk in ("junk", "hello there", "é" * 40, broken, good[:-8],
                 _seal(another, "hello"), _seal(old, "hello"),
                 # Python skips what is not base64 and stops at the padding, so
                 # these would open, and be kept with words nobody checked.
                 good[:8] + " " + good[8:], good[:8] + "!?" + good[8:],
                 _seal(keys["2"], "hello!") + "=well,shit"):
        assert _told(_send(asha, group, junk, version)) == UNREADABLE, junk
    assert _said(db, group) == []


def test_send_refuses_what_opens_here_but_on_no_phone(db):
    """connect_crypto.dart is stricter than Python about the shape of a sealed
    message, and one that only the server can open is no message."""
    asha = _person(db)
    group = _made_by(db, asha)
    key = _keys(asha, group)[1]["1"]
    b64, unb64 = main.key_service.b64, main.key_service.unb64
    good = unb64(_seal(key, "hello"))
    nonce, tag, words = good[1:13], good[14:30], good[30:]

    def shaped(size):
        """The tag cut short or long, with what is over or missing beside it."""
        rest = words + tag
        cut = len(rest) - size
        return b64(bytes([12]) + nonce + bytes([size]) + rest[cut:]
                   + rest[:cut])

    # "hello!" fills its base64 exactly, "hello" leaves spare bits in the end.
    full, spare = _seal(key, "hello!"), _seal(key, "hello")
    assert spare.endswith("=") and not full.endswith("=")
    ends = spare.rstrip("=")
    letters = ("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
               "0123456789+/")
    sloppy = (ends[:-1] + letters[letters.index(ends[-1]) + 1]
              + "=" * (len(spare) - len(ends)))
    for odd in (shaped(0), shaped(8), shaped(20), full + "=", full + "==",
                sloppy):
        assert main.key_service.open_message(unb64(key), odd), odd
        assert _told(_send(asha, group, odd)) == UNREADABLE, odd
    assert _said(db, group) == []
    _sent(_send(asha, group, shaped(16)))


def test_send_with_a_key_that_is_not_the_current_one_writes_nothing(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    old = _keys(asha, group)[1]["1"]
    _remove(asha, group, ben)
    before = _everything(db)
    # Version 2 is the current one, and nobody was ever given its key.
    for version in (1, 2, 3, 0, -1, None, 10 ** 30):
        assert _told(_send(asha, group, _seal(old, "hello"),
                           version)) == KEY_CHANGED
    assert _everything(db) == before
    assert set(_stored(db, group)) == {1}        # and none was made for it
    # What the phone does about it.
    assert _sent(_talk(asha, group))["key_version"] == 2


def test_send_with_a_key_that_will_not_open_is_refused_and_reported(
        db, sessions, monkeypatch):
    noted = []
    monkeypatch.setattr(main, "_audit", lambda *a, **k: noted.append(
        ((a, k), sessions[-1].in_transaction())))
    asha = _person(db)
    group = _made_by(db, asha)
    sealed = _seal(_keys(asha, group)[1]["1"], "hello")
    _break_key(db, group, 1)
    for _ in range(2):
        assert _told(_send(asha, group, sealed)) == NO_KEYS
    assert noted == [(_key_report(group, 1), False)]
    assert _said(db, group) == []


def test_send_refuses_a_message_that_is_empty_or_too_long(db, monkeypatch):
    asha = _person(db)
    group = _made_by(db, asha)
    key, grin = _keys(asha, group)[1]["1"], "\U0001f600"
    for empty in ("", "  \n\t "):
        assert _told(_send(asha, group, _seal(key, empty))) == EMPTY
    for words in ("a" * 2001, grin * 2001, "a" + " " * 2000):
        sealed = _seal(key, words)
        assert len(sealed) < 12000
        assert _told(_send(asha, group, sealed)) == TOO_LONG
    longest = _sent(_send(asha, group, _seal(key, grin * 2000)))
    assert _opened(key, longest["text"]) == grin * 2000
    # One that is far too long is not even opened.
    monkeypatch.setattr(main.key_service, "open_message", None)
    assert _told(_send(asha, group, _seal(key, "a" * 9000))) == TOO_LONG
    assert len(_said(db, group)) == 1


def test_send_can_reply_only_to_a_message_they_can_see(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group, other = _made_by(db, asha, cy), _made_by(db, asha, ben)
    early = _sent(_talk(asha, group))["id"]
    elsewhere = _sent(_talk(asha, other))["id"]
    _send_invites(asha, group, [ben])
    _answer(ben, group, "accept")
    joined = _lines(db, group)[-1][0]
    gone, here = (_sent(_talk(asha, group))["id"] for _ in range(2))
    db.query(main.ConnectGroupMessage).filter_by(id=gone).update(
        {"deleted_at": main._now_str()})
    db.commit()
    count = len(_said(db, group))
    for target in (elsewhere, early, gone, joined, here + 999, 0, -1, 10 ** 30):
        assert _told(_talk(ben, group, reply_to_id=target)) == NOT_HERE, target
    assert len(_said(db, group)) == count
    assert _sent(_talk(ben, group, reply_to_id=here))["reply_to_id"] == here
    # To somebody who was there it is a message like any other.
    assert _sent(_talk(cy, group, reply_to_id=early))["reply_to_id"] == early
    # With no joining point on record they can see none, as in the list.
    _set_member(db, group, ben, first_message_id=None)
    assert _told(_talk(ben, group, reply_to_id=here)) == NOT_HERE


def test_send_allows_thirty_a_minute_to_each_person_in_all_their_groups(db):
    asha = _person(db)
    ben = _friend(db, asha)
    groups = _made_by(db, asha, ben), _made_by(db, asha, ben)
    keys = [_keys(asha, g)[1]["1"] for g in groups]
    for n in range(30):
        _sent(_send(asha, groups[n % 2], _seal(keys[n % 2], "hello")))
    for group, key in zip(groups, keys):
        refused = _send(asha, group, _seal(key, "hello"))
        assert _told(refused) == TOO_MANY
        assert refused.headers["retry-after"] == "60"
        _sent(_send(ben, group, _seal(key, "hello")))
    assert [len(_said(db, g)) for g in groups] == [16, 16]
    for times in main._RATE_STORES["group_message"].values():
        times[:] = [at - 61 for at in times]     # a minute later
    _sent(_send(asha, groups[0], _seal(keys[0], "hello")))


def test_send_never_stores_repeats_or_logs_the_words(db, caplog, capfd):
    caplog.set_level("DEBUG")
    asha = _person(db)
    group = _made_by(db, asha)
    words = f"meet at {uuid.uuid4().hex}"
    key = _keys(asha, group)[1]["1"]
    answers = [_send(asha, group, _seal(key, said), **body) for said, body in (
        (words, {}), (f"{words} shit", {}), (words + " " * 2000, {}),
        (words, {"reply_to_id": 10 ** 9}), (words, {"key_version": 2}))]
    assert [a.status_code for a in answers] == [200, 400, 400, 400, 409]
    db.rollback()
    held = "".join(repr(db.execute(table.select()).all())
                   for table in main.Base.metadata.sorted_tables)
    assert answers[0].json()["text"] in held     # looked in the right place
    said = caplog.text + "".join(capfd.readouterr())
    told = "".join(a.text + repr(a.headers) for a in answers)
    for where in (held, said, told):
        assert words not in where


def test_send_never_waits_for_the_lock_everybody_shares(db, monkeypatch):
    asha = _person(db)
    group = _made_by(db, asha)
    monkeypatch.setattr(main, "_PAIR_LOCK", None)    # taking it would fail
    _sent(_talk(asha, group))


@pytest.mark.parametrize("change, answer", [
    ("sender removed", NO_GROUP), ("closed", NO_GROUP),
    ("somebody else removed", KEY_CHANGED), ("target deleted", NOT_HERE)])
def test_send_is_judged_again_when_it_is_saved(db, monkeypatch, change, answer):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    target = _sent(_talk(asha, group))["id"]
    sealed = _seal(_keys(ben, group)[1]["1"], "hello")

    def change_it():
        if change == "target deleted":
            with main.SessionLocal() as other:
                other.query(main.ConnectGroupMessage).filter_by(
                    id=target).update({"deleted_at": main._now_str()})
                other.commit()
        elif change == "closed":
            assert _close(asha, group).status_code == 200
        else:
            gone = ben if change == "sender removed" else cy
            assert _remove(asha, group, gone).status_code == 200

    _just_before_the_lock(monkeypatch, change_it)
    assert _told(_send(ben, group, sealed, reply_to_id=target)) == answer
    assert len(_said(db, group)) == 1


def test_send_that_loses_a_race_with_its_own_retry_returns_that_message(
        db, monkeypatch):
    """SQLite has no row lock, so there the unique rule settles it."""
    asha = _person(db)
    group = _made_by(db, asha)
    key, again, won = _keys(asha, group)[1]["1"], uuid.uuid4().hex, []
    _just_before_the_lock(monkeypatch, lambda: won.append(
        _send(asha, group, _seal(key, "hello"), client_id=again)))
    lost = _send(asha, group, _seal(key, "hello"), client_id=again)
    assert won[0].status_code == 200, won[0].text
    assert (lost.status_code, lost.content) == (200, won[0].content)
    assert len(_said(db, group)) == 1


def test_send_answer_is_right_for_every_kind_of_message(db):
    """The page of messages is built from the same rows."""
    asha, ben = _person(db), _person(db, "Ben")
    group = _group(db, asha, ben)
    people = main._people(db, {asha.id, ben.id})

    def shown(uid=asha.id, blocked=(), likes=None, sender=ben, **columns):
        row = db.get(main.ConnectGroupMessage, _say(
            db, group, sender, **{**dict(
                text="c2VhbGVk", encrypted=True, key_version=3, client_id=uuid.uuid4().hex,
                reply_to_id=7), **columns}))
        return row, main._group_message_out(row, uid, 1, set(blocked), people,
                                            likes and {row.id: likes})

    row, theirs = shown(likes=(2, True))
    assert theirs == {
        "id": row.id, "kind": "text", "mine": False, "sender": people[ben.id],
        "subject": None, "text": "c2VhbGVk", "encrypted": True,
        "key_version": 3, "client_id": None, "reply_to_id": 7,
        "created_at": row.created_at, "edited_at": None, "deleted": False,
        "hidden": False, "likes": 2, "liked": True}
    nothing = {"text": None, "encrypted": False, "key_version": None}
    _, hidden = shown(blocked=[ben.id])
    assert {k: hidden[k] for k in (*nothing, "sender", "hidden")} == {
        **nothing, "sender": None, "hidden": True}
    _, deleted = shown(deleted_at=main._now_str())
    assert {k: deleted[k] for k in (*nothing, "sender", "deleted")} == {
        **nothing, "sender": people[ben.id], "deleted": True}
    row, own = shown(uid=ben.id)
    assert (own["mine"], own["client_id"]) == (True, row.client_id)
    _, erased = shown(sender=None, blocked=[ben.id])
    assert (erased["sender"], erased["mine"], erased["hidden"]) == (
        None, False, False)
    _, line = shown(sender=None, kind="system", text="joined", encrypted=False,
                    key_version=None, client_id=None, subject_id=ben.id,
                    blocked=[ben.id])
    assert (line["text"], line["sender"], line["subject"], line["hidden"],
            line["encrypted"]) == ("joined", None, people[ben.id], False, False)


def test_send_answer_counts_the_likes_of_many_messages_at_once(db):
    asha, ben = _person(db), _person(db, "Ben")
    group = _group(db, asha, ben)
    ids = [_say(db, group, ben) for _ in range(5)]
    db.add_all(main.ConnectGroupMessageLike(message_id=m, user_id=p.id)
               for m, p in ((ids[0], asha), (ids[0], ben), (ids[1], ben)))
    db.commit()
    assert main._group_likes(db, asha.id, ids) == {
        ids[0]: (2, True), ids[1]: (1, False)}
    assert _queries(db, lambda: main._group_likes(db, asha.id, ids)) == 1


# What the group's own lock is for, which only Postgres can show.

def _while_sending(PG, db, send, *others):
    """The answers to `send()` and to `others`, which arrive once the message
    is written but not yet saved, and have to wait for it."""
    waiting = [True]

    def written(conn, cursor, statement, *rest):
        if waiting and statement.startswith("INSERT INTO connect_group_messages"):
            waiting.clear()
            pid = conn.exec_driver_sql("SELECT pg_backend_pid()").scalar()
            later.extend(pool.submit(call) for call in others)
            _until_blocking(PG, pid)

    later = []
    event.listen(db.get_bind(), "after_cursor_execute", written)
    try:
        with ThreadPoolExecutor(len(others)) as pool:
            return [send(), *(f.result(60) for f in later)]
    finally:
        event.remove(db.get_bind(), "after_cursor_execute", written)


def _removed_by(db, group, person):
    """A change for _overtaken_by: take them out, as the route does."""
    def remove(session):
        main._end_membership(
            session, main._lock_group(session, group.id),
            session.query(main.ConnectGroupMember).filter_by(
                group_id=group.id, user_id=person.id).one(), "removed")
    return remove


@pg_only
@pytest.mark.parametrize("who", ["the sender", "somebody else"])
def test_send_racing_a_removal_is_never_sealed_with_the_old_key_after_it(
        PG, monkeypatch, who):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
        gone = ben if who == "the sender" else cy
        refusal = NO_GROUP if who == "the sender" else KEY_CHANGED

        def start():
            group = _made_by(db, asha, ben, cy)
            sealed = _seal(_keys(ben, group)[1]["1"], "hello")
            return group, lambda: _send(ben, group, sealed)

        # The removal is there first.
        group, send = start()
        assert _told(_overtaken_by(
            PG, _removed_by(db, group, gone), send)) == refusal
        assert _said(db, group) == []

        # The message is.
        group, send = start()
        monkeypatch.setattr(main, "_PAIR_LOCK", contextlib.nullcontext())
        sent, removed = _while_sending(
            PG, db, send, lambda: _remove(asha, group, gone))
        assert removed.status_code == 200
        assert _sent(sent)["id"] < _lines(db, group)[-1][0]

        # Both at once.
        group, send = start()
        with monkeypatch.context() as racing:
            sent, removed = _together(
                racing, send, lambda: _remove(asha, group, gone),
                at="_group_for")
        assert removed.status_code == 200
        (line, what, _) = _lines(db, group)[-1]
        assert what == "removed"
        if sent.status_code == 200:
            assert sent.json()["id"] < line
        else:
            assert _told(sent) == refusal and _said(db, group) == []


@pg_only
def test_send_racing_somebody_joining_is_theirs_to_open_or_not_theirs_at_all(
        PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben, cy = _friend(db, asha), _friend(db, asha, "Cy")

        def start():
            group = _made_by(db, asha, cy)
            sealed = _seal(_keys(asha, group)[1]["1"], "hello")
            _send_invites(asha, group, [ben])
            return group, lambda: _send(asha, group, sealed)

        def check(group):
            """How many messages are Ben's to read, all of which he can."""
            first = _standing(db, group, ben)["first_message_id"]
            _, keys = _keys(ben, group)
            theirs = [m for m in _said(db, group) if m.id >= first]
            for m in theirs:
                assert _opened(keys[str(m.key_version)], m.text) == "hello"
            return len(theirs)

        def accept():
            return _answer(ben, group, "accept")

        # The message is there first, so he does not see it.
        group, send = start()
        sent, joined = _while_sending(PG, db, send, accept)
        assert (sent.status_code, joined.status_code) == (200, 200)
        assert (check(group), len(_said(db, group))) == (0, 1)

        # Somebody is removed and he joins, all while it is on its way.
        group, send = start()

        def remove_and_join():
            assert _remove(asha, group, cy).status_code == 200
            assert accept().status_code == 200

        with monkeypatch.context() as slow:
            _just_before_the_lock(slow, remove_and_join)
            assert _told(send()) == KEY_CHANGED
        assert check(group) == 0
        _sent(_talk(asha, group, "hello"))
        assert check(group) == 1

        # All three at once, in whatever order.
        for _ in range(3):
            group, send = start()
            with monkeypatch.context() as racing:
                sent, joined, removed = _together(
                    racing, send, accept, lambda: _remove(asha, group, cy),
                    at="_group_for")
            assert (joined.status_code, removed.status_code) == (200, 200)
            assert sent.status_code == 200 or _told(sent) == KEY_CHANGED
            check(group)


@pg_only
def test_send_twice_at_once_with_one_id_is_one_message(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        group = _made_by(db, asha)
        key, again = _keys(asha, group)[1]["1"], uuid.uuid4().hex
        answers = _together(monkeypatch, *[
            lambda: _send(asha, group, _seal(key, "hello"), client_id=again)
        ] * 2, at="_group_message_sent")
        assert [a.status_code for a in answers] == [200, 200], answers
        assert answers[0].content == answers[1].content
        assert len(_said(db, group)) == 1


@pg_only
def test_send_answers_are_the_same_on_postgres(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        test_send_reaches_the_group_sealed(db)
        test_send_is_for_members_and_nobody_else_learns_of_the_group(db)
        test_send_again_tells_how_the_message_is_now(db)
        test_send_refuses_what_nobody_in_the_group_could_read(db)
        test_send_with_a_key_that_is_not_the_current_one_writes_nothing(db)
        test_send_can_reply_only_to_a_message_they_can_see(db)
        test_send_answer_counts_the_likes_of_many_messages_at_once(db)


# ── Messages: reading ────────────────────────────────────────────────────────
NOTHING = {"text": None, "encrypted": False, "key_version": None}


def _ask_page(person, group, query=""):
    return _in_group(person, "GET", group, f"messages{query}")


def _page(person, group, query=""):
    """A page of the chat, as this person's phone is told it."""
    answer = _ask_page(person, group, query)
    assert answer.status_code == 200, answer.text
    assert "@" not in answer.text and BORN not in answer.text
    told = answer.json()
    assert set(told) - {"kept"} == {
        "messages", "replies", "has_more", "last_read_id"}
    return told


def _ids(told):
    return [m["id"] for m in told["messages"]]


def _mark_read(person, group, message_id):
    return _in_group(person, "POST", group, "read", message_id=message_id)


def _marked(last_read_id, unread):
    return 200, {"ok": True, "last_read_id": last_read_id, "unread": unread}


def test_page_is_the_newest_or_what_is_before_or_after_a_message(db):
    asha, ben = _person(db), _person(db, "Ben")
    group, other = (_reading_from_the_start(db, asha, ben) for _ in range(2))
    assert _page(asha, group) == {
        "messages": [], "replies": {}, "has_more": False, "last_read_id": None}
    ids = []
    for _ in range(7):
        ids.append(_say(db, group, ben))
        _say(db, other, ben)                     # never one of another group's

    def page(query):
        told = _page(asha, group, query)
        return _ids(told), told["has_more"]

    assert page("") == page("?limit=7") == page("?limit=8") == (ids, False)
    assert page("?limit=6") == (ids[1:], True)
    # Older ones: those nearest to the message named.
    assert page(f"?before={ids[5]}&limit=3") == (ids[2:5], True)
    assert page(f"?before={ids[3]}&limit=3") == (ids[:3], False)
    assert page(f"?before={ids[3]}&limit=2") == (ids[1:3], True)
    assert page(f"?before={ids[0]}") == ([], False)
    # Newer ones: again the nearest, so that nothing is skipped.
    assert page(f"?after={ids[1]}&limit=3") == (ids[2:5], True)
    assert page(f"?after={ids[3]}&limit=3") == (ids[4:], False)
    assert page(f"?after={ids[3]}&limit=2") == (ids[4:6], True)
    assert page(f"?after={ids[6]}") == ([], False)


def test_page_sizes_and_numbers_that_are_not_ones(db):
    asha = _person(db)
    group = _reading_from_the_start(db, asha)
    db.add_all(main.ConnectGroupMessage(
        group_id=group.id, sender_id=asha.id, kind="text", text="hello",
        created_at=main._now_str()) for _ in range(101))
    db.commit()
    for query, count in (("", 50), ("?limit=100", 100), ("?limit=101", 100),
                         (f"?limit={10 ** 30}", 100), ("?limit=1", 1)):
        told = _page(asha, group, query)
        assert (len(told["messages"]), told["has_more"]) == (count, True)
    for query in ("limit=0", "limit=-1", "limit=NaN", "limit=ten", "limit=1.5",
                  "before=NaN", "after=x"):
        assert _ask_page(asha, group, f"?{query}").status_code == 422, query
    assert _told(_ask_page(asha, group, "?before=5&after=2")) == _refused(
        "Ask for before or after, not both")
    # Past both ends, and past what either database can hold as a number.
    for far in (2 ** 31 - 1, 2 ** 31, 2 ** 63, 10 ** 30):
        assert len(_ids(_page(asha, group, f"?before={far}"))) == 50
        assert len(_ids(_page(asha, group, f"?after=-{far}"))) == 50
        assert _ids(_page(asha, group, f"?after={far}")) == []
        assert _ids(_page(asha, group, f"?before=-{far}")) == []
    assert _ids(_page(asha, group, "?before=0")) == []
    assert len(_ids(_page(asha, group, "?after=0"))) == 50


def test_page_never_reaches_a_message_from_before_somebody_joined(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha)
    early = [_say(db, group, asha, "about Ben") for _ in range(3)]
    _send_invites(asha, group, [ben])
    _answer(ben, group, "accept")
    line = _lines(db, group)[-1][0]
    reply = _say(db, group, asha, "as I said", reply_to_id=early[1])
    chain = _say(db, group, asha, "and again", reply_to_id=reply)
    theirs = [line, reply, chain]
    for query in ("", "?limit=100", "?after=0", f"?after={early[0]}",
                  f"?after=-{10 ** 30}", f"?before={10 ** 30}", "?after=-1"):
        answer = _ask_page(ben, group, query)
        assert "about Ben" not in answer.text
        told = answer.json()
        assert (_ids(told), told["replies"], told["has_more"]) == (
            theirs, {}, False), query
        # Not even that there was something to reply to.
        assert [m["reply_to_id"] for m in told["messages"]] == [
            None, None, reply]
    for query in (f"?before={line}", f"?before={early[2]}", "?before=0"):
        told = _page(ben, group, query)
        assert (_ids(told), told["has_more"]) == ([], False), query
    # The same in a quote that is itself a reply.
    told = _page(ben, group, f"?after={reply}")
    assert _ids(told) == [chain]
    assert told["replies"][str(reply)]["reply_to_id"] is None
    # Asha was there, and sees all of it.
    told = _page(asha, group, f"?after={line}")
    assert told["messages"][0]["reply_to_id"] == early[1]
    assert told["replies"][str(early[1])]["text"] == "about Ben"
    # With no joining point on record there is nothing at all.
    _set_member(db, group, ben, first_message_id=None)
    for query in ("", "?after=0", f"?before={chain + 1}"):
        told = _page(ben, group, query)
        assert (_ids(told), told["replies"], told["has_more"]) == (
            [], {}, False)


def test_page_for_somebody_who_came_back_starts_at_their_return(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    then = _say(db, group, ben, "while he was here", client_id="then")
    answered = _say(db, group, ben, "to that", client_id="answered",
                    reply_to_id=then)
    assert _leave(ben, group).status_code == 200
    _say(db, group, asha, "while he was away")
    _set_member(db, group, ben, responded_at=_days_ago(30))
    _send_invites(asha, group, [ben])
    assert _answer(ben, group, "accept").status_code == 200
    line = _lines(db, group)[-1][0]
    told = _page(ben, group, "?after=0")
    assert (_ids(told), told["has_more"], told["last_read_id"]) == (
        [line], False, line)
    after = _say(db, group, asha, "welcome back", reply_to_id=then)
    told = _page(ben, group)
    assert (_ids(told), told["replies"]) == ([line, after], {})
    assert told["messages"][1]["reply_to_id"] is None
    # One message alone goes by the same rule: here, his own sent again.
    row = main._group_message_sent(db, group.id, ben.id, line, "answered")
    assert (row["id"], row["reply_to_id"]) == (answered, None)


def test_page_and_read_are_for_members_and_nobody_else_learns_of_it(db):
    asha = _person(db)
    invited, outsider, left, removed = (_person(db) for _ in range(4))
    group, closed = (_reading_from_the_start(db, asha) for _ in range(2))
    said = _say(db, group, asha)
    _say(db, closed, asha)
    for person, status in ((invited, "invited"), (left, "left"),
                           (removed, "removed")):
        _join(db, group, person, status=status, role="admin")
        _set_member(db, group, person, first_message_id=1)
    assert _close(asha, closed).status_code == 200
    asks = (lambda p, g: _ask_page(p, g),
            lambda p, g: _ask_page(p, g, f"?before={said + 1}"),
            lambda p, g: _mark_read(p, g, said))
    for person, where in ((invited, group), (outsider, group), (left, group),
                          (removed, group), (asha, closed)):
        for ask in asks:
            refused = ask(person, where)
            assert _told(refused) == NO_GROUP
            assert refused.content == ask(person, "made-up").content
    for person in (invited, left, removed):
        assert _standing(db, group, person)["last_read_id"] is None
    path = f"/api/connect/groups/{group.ref}"
    assert client.get(f"{path}/messages").status_code == 401
    assert client.post(f"{path}/read", json={"message_id": 1}).status_code == 401
    # Somebody restricted may not send, but may read.
    _restrict(db, asha)
    assert _ids(_page(asha, group)) == [said]
    assert _told(_mark_read(asha, group, said)) == _marked(said, 0)


def test_page_does_not_say_what_a_deleted_or_hidden_message_answered(db):
    asha, ben = _person(db), _person(db, "Ben")
    group = _reading_from_the_start(db, asha, ben)
    quoted = _say(db, group, asha, "quoted")
    _say(db, group, ben, "an answer", reply_to_id=quoted)
    end = f"?after={quoted}"
    told = _page(asha, group, end)
    assert set(told["replies"]) == {str(quoted)}
    for change in ("hidden", "deleted"):
        if change == "hidden":
            _block(db, asha, ben)
        else:
            db.query(main.ConnectBlock).delete()
            db.query(main.ConnectGroupMessage).filter_by(
                group_id=group.id, sender_id=ben.id).update(
                    {"deleted_at": main._now_str()})
            db.commit()
        told = _page(asha, group, end)
        assert told["messages"][0][change] is True
        assert told["messages"][0]["reply_to_id"] is None
        assert told["replies"] == {}


def test_page_hides_somebody_the_caller_blocked_from_the_caller_alone(db):
    asha, ben, cy = _person(db), _person(db, "Ben"), _person(db, "Cy")
    group = _reading_from_the_start(db, asha, ben, cy)
    first = _say(db, group, ben, "c2VhbGVk", encrypted=True, key_version=1,
                 client_id="first")
    _say(db, group, asha, "from Asha", reply_to_id=first)
    second = _say(db, group, ben, "more from Ben", reply_to_id=first)
    _say(db, group, None, "renamed", kind="system", subject_id=ben.id)

    def seen(person):
        """The whole chat, then the end of it, which quotes `first`."""
        return [_ask_page(person, group, q).content
                for q in ("", f"?after={first}", "?limit=2")]

    before = {p.id: seen(p) for p in (asha, ben, cy)}
    _block(db, asha, ben)
    # He is told exactly what he was told before.
    assert seen(ben) == before[ben.id]
    assert seen(cy) == before[cy.id]
    told, was = _page(asha, group), json.loads(before[asha.id][0])
    assert _ids(told) == _ids(was)
    for now, then in zip(told["messages"], was["messages"]):
        # Not even what they were answering.
        assert now == ({**then, **NOTHING, "sender": None, "hidden": True,
                        "reply_to_id": None}
                       if now["id"] in (first, second) else then)
    # Nor is he shown by being quoted.
    answer = _ask_page(asha, group, f"?after={first}")
    assert "c2VhbGVk" not in answer.text and "more from" not in answer.text
    quote = answer.json()["replies"][str(first)]
    assert (quote["text"], quote["sender"], quote["hidden"]) == (
        None, None, True)
    # And what she says still reaches him, with her name on it.
    said = _say(db, group, asha, "after the block")
    last = _page(ben, group)["messages"][-1]
    assert (last["id"], last["text"], last["sender"]["name"]) == (
        said, "after the block", "Asha")


def test_page_shows_deleted_erased_system_and_liked_messages(db):
    asha, ben, cy = _person(db), _person(db, "Ben"), _person(db, "Cy")
    group = _reading_from_the_start(db, asha, ben, cy)
    when = main._now_str()
    deleted = _say(db, group, ben, "c2VhbGVk", encrypted=True, key_version=1,
                   deleted_at=when)
    erased = _say(db, group, None, "from nobody")
    joined = _say(db, group, None, "joined", kind="system", subject_id=ben.id)
    gone = _say(db, group, cy, "from Cy")
    liked = _say(db, group, ben, "liked", client_id="bens",
                 reply_to_id=deleted)
    db.add_all(main.ConnectGroupMessageLike(message_id=m, user_id=p.id)
               for m, p in ((liked, asha), (liked, ben), (gone, ben)))
    db.commit()
    _account(db, cy, "Deleted")
    told = _page(asha, group)
    assert _ids(told) == [deleted, erased, joined, gone, liked]
    a, b, c, d, e = told["messages"]
    him = {"public_id": ben.handle, "name": "Ben", "photo_url": ben.photo}
    assert {k: a[k] for k in (*NOTHING, "deleted", "sender")} == {
        **NOTHING, "deleted": True, "sender": him}
    assert (b["text"], b["sender"], b["subject"]) == ("from nobody", None, None)
    assert (c["kind"], c["text"], c["sender"], c["subject"]) == (
        "system", "joined", None, him)
    assert (d["text"], d["sender"], d["likes"], d["liked"]) == (
        "from Cy", None, 1, False)
    assert (e["likes"], e["liked"], e["client_id"], e["reply_to_id"]) == (
        2, True, None, deleted)
    assert _page(ben, group)["messages"][-1]["client_id"] == "bens"
    # Quoted from another page, it is still a message without its words.
    told = _page(asha, group, "?limit=1")
    assert _ids(told) == [liked]
    assert told["replies"] == {str(deleted): a}


def test_page_gives_sealed_text_exactly_as_it_was_sent(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    sealed = _seal(_keys(asha, group)[1]["1"], "the ferry at nine?")
    sent = _sent(_send(asha, group, sealed))
    last = _page(ben, group)["messages"][-1]
    assert (last["id"], last["text"], last["encrypted"]) == (
        sent["id"], sealed, True)
    assert _opened(_keys(ben, group)[1][str(last["key_version"])],
                   last["text"]) == "the ferry at nine?"
    # Her own page holds the very answer that sending gave her.
    assert _page(asha, group)["messages"][-1] == sent


def test_page_copes_with_a_card_that_has_no_handle_yet(db):
    """Giving it one commits, in the middle of building the answer."""
    asha, ben = _person(db), _person(db, "Ben")
    group = _reading_from_the_start(db, asha, ben)
    ids = [_say(db, group, ben) for _ in range(2)]
    _set_member(db, group, asha, last_read_id=ids[0])
    db.query(main.ConnectProfile).filter_by(user_id=ben.id).update(
        {"public_id": None})
    db.commit()
    told = _page(asha, group)
    assert told["messages"][1]["sender"]["public_id"]
    assert told["last_read_id"] == ids[0]


def test_page_and_read_take_no_lock_and_page_costs_the_same(db, monkeypatch):
    asha, ben = _person(db), _person(db, "Ben")
    group = _reading_from_the_start(db, asha, ben)
    ids = [_say(db, group, ben) for _ in range(2)]
    for _ in range(18):
        ids.append(_say(db, group, ben, reply_to_id=ids[0]))
    monkeypatch.setattr(main, "_PAIR_LOCK", None)    # taking it would fail
    monkeypatch.setattr(main, "_lock_group", None)
    _page(asha, group)
    few = _queries(db, lambda: _page(asha, group, "?limit=2"))
    assert _queries(db, lambda: _page(asha, group, "?limit=19")) == few
    assert _told(_mark_read(asha, group, ids[-1])) == _marked(ids[-1], 0)


def test_read_moves_forward_only_and_never_past_the_end(db):
    asha, ben = _person(db), _person(db, "Ben")
    group, other = (_reading_from_the_start(db, asha, ben) for _ in range(2))
    assert _told(_mark_read(asha, group, 5)) == _marked(None, 0)
    ids = []
    for _ in range(4):
        ids.append(_say(db, group, ben))
        elsewhere = _say(db, other, ben)

    def read(message_id, last, unread):
        assert _told(_mark_read(asha, group, message_id)) == _marked(
            last, unread), message_id
        # The chat list and the page say the same.
        (mine,) = [g for g in _list(asha)["groups"] if g["ref"] == group.ref]
        assert mine["unread"] == unread
        assert _page(asha, group)["last_read_id"] == last

    for nothing in (0, -1, -10 ** 30):
        read(nothing, None, 4)
    read(ids[1], ids[1], 2)
    read(ids[0], ids[1], 2)                      # never back
    read(ids[1], ids[1], 2)
    # Not one of this group's: up to the newest one before it.
    assert ids[2] < ids[2] + 1 < ids[3]
    read(ids[2] + 1, ids[2], 1)
    for beyond in (elsewhere, 2 ** 31, 2 ** 63, 10 ** 30):
        read(beyond, ids[3], 0)
    # So what is said next still counts as new.
    read(-1, ids[3], 0)
    _say(db, group, ben)
    read(ids[3], ids[3], 1)
    # Nobody else is told, and it is her own place alone that moved.
    assert _standing(db, group, ben)["last_read_id"] is None
    assert _in_group(asha, "POST", group, "read").status_code == 422


def test_read_never_starts_before_somebody_joined(db):
    asha, ben = _person(db), _person(db, "Ben")
    group = _reading_from_the_start(db, asha)
    early = _say(db, group, asha, "about Ben")
    _join(db, group, ben)
    _set_member(db, group, ben, first_message_id=early + 1)
    assert _told(_mark_read(ben, group, early)) == _marked(None, 0)
    assert _told(_mark_read(ben, group, 10 ** 30)) == _marked(None, 0)
    after = _say(db, group, asha, "welcome")
    assert _told(_mark_read(ben, group, early)) == _marked(None, 1)
    assert _told(_mark_read(ben, group, after)) == _marked(after, 0)
    # With no joining point on record there is nothing to have read.
    _set_member(db, group, ben, first_message_id=None, last_read_id=None)
    assert _told(_mark_read(ben, group, after)) == _marked(None, 0)


@pytest.mark.parametrize("status", ["removed", "erased"])
def test_read_by_somebody_removed_meanwhile_changes_nothing(
        db, monkeypatch, status):
    """There is no lock, so the write itself has to ask."""
    asha, ben = _person(db), _person(db, "Ben")
    group = _reading_from_the_start(db, asha, ben)
    said = _say(db, group, asha)
    look = main._group_messages_seen

    def then_removed(*args, **how):
        found = look(*args, **how)
        with main.SessionLocal() as other:
            theirs = other.query(main.ConnectGroupMember).filter_by(
                group_id=group.id, user_id=ben.id)
            if status == "erased":
                theirs.delete()
            else:
                theirs.update({"status": status})
            other.commit()
        return found

    monkeypatch.setattr(main, "_group_messages_seen", then_removed)
    assert _told(_mark_read(ben, group, said)) == NO_GROUP
    if status == "removed":
        assert _standing(db, group, ben)["last_read_id"] is None


@pg_only
def test_read_twice_at_once_ends_at_the_later_message(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha, ben = _person(db), _person(db, "Ben")
        group = _reading_from_the_start(db, asha, ben)
        ids = [_say(db, group, ben) for _ in range(3)]
        with monkeypatch.context() as racing:
            answers = _together(
                racing, *[lambda n=n: _mark_read(asha, group, n)
                          for n in ids[:2]], at="_group_messages_seen")
        assert [a.status_code for a in answers] == [200, 200], answers
        assert _standing(db, group, asha)["last_read_id"] == ids[1]

        # The earlier one waiting for the later one's row, which is the order
        # that would take her back if it went by what it had read.
        def later(session):
            session.query(main.ConnectGroupMember).filter_by(
                group_id=group.id, user_id=asha.id).update(
                    {"last_read_id": ids[2]})

        _set_member(db, group, asha, last_read_id=None)
        answer = _overtaken_by(PG, later,
                               lambda: _mark_read(asha, group, ids[0]))
        assert _told(answer) == _marked(ids[2], 0)


@pg_only
def test_page_and_read_are_the_same_on_postgres(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        test_page_is_the_newest_or_what_is_before_or_after_a_message(db)
        test_page_sizes_and_numbers_that_are_not_ones(db)
        test_page_never_reaches_a_message_from_before_somebody_joined(db)
        test_page_hides_somebody_the_caller_blocked_from_the_caller_alone(db)
        test_page_shows_deleted_erased_system_and_liked_messages(db)
        test_read_moves_forward_only_and_never_past_the_end(db)
        test_read_never_starts_before_somebody_joined(db)


# ── Messages: edit, delete, like ─────────────────────────────────────────────
GONE = (404, {"detail": "Message not found"})
NOT_YOURS = (403, {"detail": "You can only change your own messages"})
TOO_LATE = (403, {"detail": "Messages can only be changed within 10 minutes"})
TOO_OLD = (400, {"detail": "Message is too old"})
RESTRICTED = (403, {"detail": main._RESTRICTED_COPY})
DONE = (200, {"ok": True})


def _edit(person, group, message_id, sealed, version=1, **body):
    """The answer to this person changing a message to text already sealed."""
    return _in_group(person, "PATCH", group, f"messages/{message_id}", **{
        **dict(text=sealed, encrypted=True, key_version=version), **body})


def _reword(person, group, message_id, words="no, at ten"):
    """...and to words, sealed with the newest key they are given."""
    version, keys = _keys(person, group)
    return _edit(person, group, message_id, _seal(keys[str(version)], words),
                 version)


def _delete(person, group, message_id):
    return _in_group(person, "DELETE", group, f"messages/{message_id}")


def _like(person, group, message_id, liked=True):
    return _in_group(person, "POST", group, f"messages/{message_id}/like",
                     liked=liked)


def _liked(liked, likes):
    return 200, {"liked": liked, "likes": likes}


def _set_message(db, message_id, **columns):
    db.rollback()
    db.query(main.ConnectGroupMessage).filter_by(id=message_id).update(columns)
    db.commit()


def _message(db, message_id):
    """Every column of one message."""
    db.rollback()
    table = main.ConnectGroupMessage.__table__
    return dict(db.execute(table.select().where(
        table.c.id == message_id)).mappings().one())


def _likers(db, message_id):
    db.rollback()
    return sorted(uid for (uid,) in db.query(
        main.ConnectGroupMessageLike.user_id).filter_by(message_id=message_id))


def test_edit_delete_and_like_are_for_members_and_nobody_else_learns_of_it(db):
    asha = _person(db)
    invited, outsider, left, removed = (_person(db) for _ in range(4))
    group, closed = _made_by(db, asha), _made_by(db, asha)
    ours = _sent(_talk(asha, group))["id"]
    shut = _sent(_talk(asha, closed))["id"]
    for person, status in ((invited, "invited"), (left, "left"),
                           (removed, "removed")):
        _join(db, group, person, status=status, role="admin")
        _set_member(db, group, person, first_message_id=1)
    assert _close(asha, closed).status_code == 200
    before = _rows(db), _everything(db)
    asks = (lambda p, g, m: _edit(p, g, m, "junk"), _delete, _like,
            lambda p, g, m: _like(p, g, m, False))
    for person, where, said in (
            *((p, group, ours) for p in (invited, outsider, left, removed)),
            (asha, closed, shut)):
        for ask in asks:
            for message_id in (said, 10 ** 9):
                refused = ask(person, where, message_id)
                assert _told(refused) == NO_GROUP
                assert refused.content == ask(person, "made-up", said).content
    path = f"/api/connect/groups/{group.ref}/messages/{ours}"
    assert client.patch(path, json={}).status_code == 401
    assert client.delete(path).status_code == 401
    assert client.post(f"{path}/like", json={"liked": True}).status_code == 401
    assert (_rows(db), _everything(db)) == before


def test_edit_delete_and_like_find_only_a_message_they_can_see(db):
    """Ben is an admin and all of these are his own, so that nothing but not
    seeing them can stop him."""
    asha = _person(db)
    ben = _friend(db, asha)
    group, other = _made_by(db, asha, ben), _made_by(db, asha, ben)
    assert _set_role(asha, group, ben, "admin").status_code == 200
    early, gone, here = (_sent(_talk(ben, group))["id"] for _ in range(3))
    elsewhere = _sent(_talk(ben, other))["id"]
    line = _lines(db, group)[-1][0]
    _set_message(db, line, sender_id=ben.id)
    _set_message(db, gone, deleted_at=main._now_str())
    _set_member(db, group, ben, first_message_id=early + 1)
    before = _rows(db), _everything(db)
    unseen = (elsewhere, early, gone, line, here + 999, 0, -1, 2 ** 31,
              2 ** 63, 10 ** 30)
    for message_id in unseen:
        for answer in (_reword(ben, group, message_id),
                       _delete(ben, group, message_id),
                       _like(ben, group, message_id),
                       _like(ben, group, message_id, False)):
            assert _told(answer) == GONE, message_id
    # With no joining point on record they can see none.
    _set_member(db, group, ben, first_message_id=None)
    for ask in (_reword, _delete, _like):
        assert _told(ask(ben, group, here)) == GONE
    _set_member(db, group, ben, first_message_id=early + 1)
    assert (_rows(db), _everything(db)) == before
    _sent(_reword(ben, group, here))
    assert _told(_like(ben, group, here)) == _liked(True, 1)
    assert _told(_delete(ben, group, here)) == DONE


def test_edit_changes_the_words_for_everybody(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    first = _sent(_talk(asha, group))
    sent = _sent(_talk(asha, group, reply_to_id=first["id"]))
    assert _told(_like(ben, group, sent["id"])) == _liked(True, 1)
    key = _keys(asha, group)[1]["1"]
    sealed = _seal(key, "no, at ten")
    told = _sent(_edit(asha, group, sent["id"], f" {sealed}\n"))
    assert told["edited_at"]
    assert told == {**sent, "text": sealed, "edited_at": told["edited_at"],
                    "likes": 1}
    row = _message(db, sent["id"])
    assert (row["text"], row["encrypted"], row["key_version"],
            row["edited_at"], row["created_at"], row["client_id"]) == (
        sealed, True, 1, told["edited_at"], sent["created_at"],
        sent["client_id"])
    assert _page(asha, group)["messages"][-1] == told
    theirs = _keys(ben, group)[1]
    shown, last = _page(ben, group)["messages"][-1], _listed(ben)
    assert shown["edited_at"] == told["edited_at"]
    for seen in (shown, last["last_message"]):
        assert seen["id"] == sent["id"]
        assert _opened(theirs[str(seen["key_version"])],
                       seen["text"]) == "no, at ten"
    assert last["unread"] == 2                   # no new message
    assert _message(db, first["id"])["text"] == first["text"]


def test_edit_and_delete_of_somebody_elses_message_are_refused(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    his, erased = (_sent(_talk(ben, group))["id"] for _ in range(2))
    _set_message(db, erased, sender_id=None)
    before = _everything(db)
    for message_id in (his, erased):
        assert _told(_reword(cy, group, message_id)) == NOT_YOURS
        assert _told(_delete(cy, group, message_id)) == NOT_YOURS
        # An admin may take words away, and never put any in a mouth.
        assert _told(_reword(asha, group, message_id)) == NOT_YOURS
    assert _everything(db) == before


def test_edit_and_delete_of_ones_own_message_stop_after_ten_minutes(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(ben, group))["id"]
    # One second past, and dates that cannot be read, which must never mean
    # for ever.
    for sent_at, refusal in (
            (_days_ago(0, 601), TOO_LATE), (_days_ago(400), TOO_LATE),
            *((odd, TOO_OLD) for odd in (
                None, "", "yesterday", "NaN", "2026-02-30 10:00:00",
                main._now_str().replace(" ", "T")))):
        _set_message(db, said, created_at=sent_at)
        before = _everything(db)
        assert _told(_reword(ben, group, said)) == refusal, sent_at
        assert _told(_delete(ben, group, said)) == refusal, sent_at
        assert _everything(db) == before
        main._RATE_STORES.clear()
    _set_message(db, said, created_at=_days_ago(0, 590))
    _sent(_reword(ben, group, said))
    # Changing it does not start the ten minutes again.
    _set_message(db, said, created_at=_days_ago(0, 601))
    assert _told(_reword(ben, group, said)) == TOO_LATE
    _set_message(db, said, created_at=_days_ago(0, 590))
    assert _told(_delete(ben, group, said)) == DONE


def test_edit_goes_through_the_checks_of_sending(db, monkeypatch):
    """Or what is refused on the way in could be sent clean and then edited."""
    asha = _person(db)
    group = _made_by(db, asha)
    said, key = _sent(_talk(asha, group))["id"], _keys(asha, group)[1]["1"]
    before = _everything(db)
    took, lock = [], main._lock_group
    monkeypatch.setattr(main, "_lock_group",
                        lambda *a: (took.append(a), lock(*a))[1])
    for words, refusal in (("well, shit", RUDE), ("s\u200ch\u200ci\u200ct", RUDE),
                           (" \n ", EMPTY), ("a" * 2001, TOO_LONG)):
        assert _told(_edit(asha, group, said, _seal(key, words))) == refusal
    assert _told(_edit(asha, group, said, "")) == EMPTY
    assert _told(_edit(asha, group, said, "junk")) == UNREADABLE
    assert _told(_edit(asha, group, said, "hello", encrypted=False)) == _refused(
        "Message must be encrypted")
    assert _told(_in_group(asha, "PATCH", group, f"messages/{said}",
                           text="hello")) == _refused("Message must be encrypted")
    assert _everything(db) == before and took == []


def test_edit_shares_the_allowance_of_sending(db):
    """Each one reaches everybody, as a message does."""
    asha = _person(db)
    group = _made_by(db, asha)
    said, key = _sent(_talk(asha, group))["id"], _keys(asha, group)[1]["1"]
    for _ in range(14):
        _sent(_send(asha, group, _seal(key, "hello")))
        _sent(_edit(asha, group, said, _seal(key, "hello")))
    _sent(_edit(asha, group, said, _seal(key, "the last")))
    before = _everything(db)
    assert _told(_edit(asha, group, said, _seal(key, "hello"))) == TOO_MANY
    assert _told(_send(asha, group, _seal(key, "hello"))) == TOO_MANY
    assert _everything(db) == before
    assert _told(_delete(asha, group, said)) == DONE     # never held up by it


def test_edit_after_a_removal_is_closed_to_whoever_was_removed(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said, old = _sent(_talk(asha, group))["id"], _keys(ben, group)[1]["1"]
    assert _remove(asha, group, ben).status_code == 200
    before = _everything(db)
    # Version 2 is the current one, and nobody was given its key yet.
    for version in (1, 2, 3, None):
        assert _told(_edit(asha, group, said, _seal(old, "no, at ten"),
                           version)) == KEY_CHANGED
    assert _everything(db) == before
    told = _sent(_reword(asha, group, said))
    assert told["key_version"] == _message(db, said)["key_version"] == 2
    assert _opened(old, told["text"]) is None
    assert _opened(_keys(asha, group)[1]["2"], told["text"]) == "no, at ten"


@pytest.mark.parametrize("change, answer", [
    ("removed", NO_GROUP), ("closed", NO_GROUP),
    ("somebody else removed", KEY_CHANGED), ("deleted", GONE),
    ("too late", TOO_LATE)])
def test_edit_is_judged_again_when_it_is_saved(db, monkeypatch, change, answer):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    said = _sent(_talk(ben, group))
    sealed = _seal(_keys(ben, group)[1]["1"], "no, at ten")

    def change_it():
        if change == "deleted":
            assert _told(_delete(asha, group, said["id"])) == DONE
        elif change == "too late":
            with main.SessionLocal() as other:
                _set_message(other, said["id"], created_at=_days_ago(1))
        elif change == "closed":
            assert _close(asha, group).status_code == 200
        else:
            assert _remove(asha, group, ben if change == "removed"
                           else cy).status_code == 200

    _just_before_the_lock(monkeypatch, change_it)
    assert _told(_edit(ben, group, said["id"], sealed)) == answer
    row = _message(db, said["id"])
    assert row["edited_at"] is None
    assert row["text"] == (None if change == "deleted" else said["text"])


def test_delete_by_an_admin_takes_anybodys_at_any_time(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    assert _set_role(asha, group, ben, "admin").status_code == 200
    own, hers, blocked, erased, deleted, undated, last = (
        _sent(_talk(p, group))["id"] for p in (ben, asha, cy, cy, cy, cy, cy))
    for message_id in (own, hers, blocked, erased, deleted, last):
        _set_message(db, message_id, created_at=_days_ago(400))
    _set_message(db, erased, sender_id=None)
    _set_message(db, undated, created_at=None)
    _block(db, ben, cy)
    assert _page(ben, group)["messages"][-1]["hidden"] is True
    for message_id in (own, hers, blocked, erased, undated):
        assert _told(_delete(ben, group, message_id)) == DONE
    _account(db, cy, "Deleted")
    assert _told(_delete(ben, group, deleted)) == DONE
    # An admin no longer, he may not.
    assert _set_role(asha, group, ben, "member").status_code == 200
    assert _told(_delete(ben, group, last)) == NOT_YOURS
    assert [m.id for m in _said(db, group) if not m.deleted_at] == [last]


def test_delete_leaves_neither_the_words_nor_the_likes(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    kept = _sent(_talk(asha, group, "still here"))
    key, ours = _keys(asha, group)[1]["1"], uuid.uuid4().hex
    words = f"meet at {uuid.uuid4().hex}"
    first, second = _seal(key, words), _seal(key, f"{words} or later")
    said = _sent(_send(asha, group, first, client_id=ours,
                       reply_to_id=kept["id"]))["id"]
    _sent(_edit(asha, group, said, second))
    answer = _sent(_talk(ben, group, "fine", reply_to_id=said))["id"]
    for person in (asha, ben):
        assert _like(person, group, said).status_code == 200
        assert _like(person, group, kept["id"]).status_code == 200
    assert _listed(ben)["unread"] == 2

    def held():
        db.rollback()
        return "".join(repr(db.execute(table.select()).all())
                       for table in main.Base.metadata.sorted_tables)

    assert second in held()                      # looked in the right place
    was = _message(db, said)
    assert _told(_delete(asha, group, said)) == DONE
    now = _message(db, said)
    assert now["deleted_at"]
    assert now == {**was, "text": None, "encrypted": False, "key_version": None,
                   "edited_at": None, "deleted_at": now["deleted_at"]}
    for secret in (words, first, second):
        assert secret not in held()
    assert _likers(db, said) == []
    assert _likers(db, kept["id"]) == sorted((asha.id, ben.id))
    for person in (asha, ben):
        told = _page(person, group, f"?after={said}")
        quote = told["replies"][str(said)]
        assert told["messages"][0]["reply_to_id"] == said
        for shown in (quote, _page(person, group)["messages"][-2]):
            assert {k: shown[k] for k in (
                "id", *NOTHING, "deleted", "edited_at", "likes", "liked",
                "reply_to_id")} == {
                "id": said, **NOTHING, "deleted": True, "edited_at": None,
                "likes": 0, "liked": False, "reply_to_id": None}
    assert _listed(ben)["unread"] == 1
    # The last thing said, taken back, is still the last thing in the list.
    assert _told(_delete(ben, group, answer)) == DONE
    last = _listed(asha)
    assert (last["last_message"]["id"], last["last_message"]["deleted"],
            last["last_message"]["text"], last["unread"]) == (
        answer, True, None, 0)
    # Once it is gone it is gone, for whoever asks.
    before = _everything(db)
    for person in (asha, ben):
        assert _told(_delete(person, group, said)) == GONE
    # Sent again by a phone that never heard it had arrived, it stays deleted.
    late = _sent(_send(asha, group, first, client_id=ours))
    assert (late["id"], late["deleted"], late["text"]) == (said, True, None)
    assert _everything(db) == before


def test_edit_and_like_are_closed_to_somebody_restricted_but_not_undoing(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said, other = (_sent(_talk(ben, group))["id"] for _ in range(2))
    assert _told(_like(ben, group, said)) == _liked(True, 1)
    _restrict(db, ben)
    before = _everything(db)
    assert _told(_reword(ben, group, said)) == RESTRICTED
    assert _told(_like(ben, group, other)) == RESTRICTED
    assert _everything(db) == before and _likers(db, other) == []
    # Taking something back reaches nobody.
    assert _told(_like(ben, group, said, False)) == _liked(False, 0)
    assert _told(_delete(ben, group, said)) == DONE


def test_like_and_unlike_say_what_is_wanted_so_a_retry_changes_nothing(db):
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha, "Cy")
    group = _made_by(db, asha, ben, cy)
    said = _sent(_talk(ben, group))["id"]
    assert _told(_like(asha, group, said, False)) == _liked(False, 0)
    for _ in range(2):
        assert _told(_like(asha, group, said)) == _liked(True, 1)
        assert _likers(db, said) == [asha.id]
    # One's own as well, as in a one-to-one chat.
    assert _told(_like(ben, group, said)) == _liked(True, 2)
    shown = _page(cy, group)["messages"][-1]
    assert (shown["likes"], shown["liked"]) == (2, False)
    assert _told(_like(cy, group, said, False)) == _liked(False, 2)
    for _ in range(2):
        assert _told(_like(asha, group, said, False)) == _liked(False, 1)
        assert _likers(db, said) == [ben.id]
    db.rollback()
    assert db.query(main.ConnectGroupMessageLike.created_at).filter_by(
        message_id=said).scalar()
    for odd in ({}, {"liked": None}, {"liked": "perhaps"}):
        assert client.post(
            f"/api/connect/groups/{group.ref}/messages/{said}/like", json=odd,
            headers=_headers(asha)).status_code == 422


def test_like_and_a_block_reveal_nothing_to_the_blocked(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    his, hers = (_sent(_talk(p, group))["id"] for p in (ben, asha))
    assert _told(_like(asha, group, his)) == _liked(True, 1)
    _block(db, asha, ben)
    # Asha is shown nothing of his message, so there is nothing to like, but
    # she can still take back the like she gave it before...
    assert _told(_like(asha, group, his)) == GONE
    assert _likers(db, his) == [asha.id]
    for _ in range(2):
        assert _told(_like(asha, group, his, False)) == _liked(False, 0)
    assert _told(_like(asha, group, his)) == GONE
    assert _likers(db, his) == []
    # ...and he is told exactly what he would be without the block.
    assert _told(_like(ben, group, hers)) == _liked(True, 1)
    assert _told(_like(ben, group, his)) == _liked(True, 1)
    # His like counts for her too.
    assert _page(asha, group)["messages"][-1]["likes"] == 1
    assert _told(_like(asha, group, hers)) == _liked(True, 2)


def test_like_has_an_allowance_of_its_own(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    said = _sent(_talk(asha, group))["id"]
    for n in range(60):
        assert _like(asha, group, said, n % 2 == 0).status_code == 200
    for wanted in (True, False):
        assert _told(_like(asha, group, said, wanted)) == TOO_MANY
    assert _told(_like(ben, group, said)) == _liked(True, 1)
    _sent(_talk(asha, group))


def test_like_that_loses_a_race_with_its_own_retry_is_one_like(db, monkeypatch):
    """SQLite has no row lock, so there the unique rule settles it."""
    asha = _person(db)
    group = _made_by(db, asha)
    said, now, won = _sent(_talk(asha, group))["id"], main._now_str, []

    def overtaken():
        monkeypatch.setattr(main, "_now_str", now)
        won.append(_told(_like(asha, group, said)))
        return now()

    monkeypatch.setattr(main, "_now_str", overtaken)
    lost = _told(_like(asha, group, said))
    assert [lost] == won == [_liked(True, 1)]
    assert _likers(db, said) == [asha.id]


def test_edit_delete_and_like_never_wait_for_the_lock_everybody_shares(
        db, monkeypatch):
    asha = _person(db)
    group = _made_by(db, asha)
    said = _sent(_talk(asha, group))["id"]
    monkeypatch.setattr(main, "_PAIR_LOCK", None)    # taking it would fail
    _sent(_reword(asha, group, said))
    assert _told(_like(asha, group, said)) == _liked(True, 1)
    assert _told(_delete(asha, group, said)) == DONE


@pg_only
def test_edit_racing_a_delete_never_brings_the_words_back(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben = _friend(db, asha)
        group = _made_by(db, asha, ben)
        key = _keys(ben, group)[1]["1"]

        def start():
            said = _sent(_talk(ben, group))["id"]
            return said, lambda: _edit(ben, group, said,
                                       _seal(key, "no, at ten"))

        def changed(message_id, **columns):
            """A change for _overtaken_by, under the group's lock."""
            def change(session):
                main._lock_group(session, group.id)
                session.query(main.ConnectGroupMessage).filter_by(
                    id=message_id).update(columns)
            return change

        def is_blank(message_id):
            row = _message(db, message_id)
            assert row["deleted_at"]
            assert (row["text"], row["edited_at"]) == (None, None)

        # The delete is there first.
        said, edit = start()
        assert _told(_overtaken_by(PG, changed(
            said, deleted_at=main._now_str(), text=None), edit)) == GONE
        is_blank(said)
        # The edit is.
        said, _ = start()
        assert _told(_overtaken_by(PG, changed(
            said, edited_at=main._now_str(), text="bmV3"),
            lambda: _delete(ben, group, said))) == DONE
        is_blank(said)
        # Both at once.
        for _ in range(3):
            said, edit = start()
            with monkeypatch.context() as racing:
                edited, deleted = _together(
                    racing, edit, lambda: _delete(asha, group, said),
                    at="_group_for")
            assert _told(deleted) == DONE
            assert edited.status_code == 200 or _told(edited) == GONE
            is_blank(said)


@pg_only
def test_like_racing_a_delete_leaves_no_like_behind(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben = _friend(db, asha)
        group = _made_by(db, asha, ben)

        # The delete is there first.
        said = _sent(_talk(ben, group))["id"]

        def delete(session):
            main._lock_group(session, group.id)
            session.query(main.ConnectGroupMessage).filter_by(id=said).update(
                {"deleted_at": main._now_str(), "text": None})

        assert _told(_overtaken_by(
            PG, delete, lambda: _like(asha, group, said))) == GONE
        assert _likers(db, said) == []

        # The like is.
        said = _sent(_talk(ben, group))["id"]

        def like(session):
            main._lock_group(session, group.id)
            session.add(main.ConnectGroupMessageLike(message_id=said,
                                                     user_id=asha.id))

        assert _told(_overtaken_by(
            PG, like, lambda: _delete(ben, group, said))) == DONE
        assert _likers(db, said) == []

        # Both at once.
        for _ in range(3):
            said = _sent(_talk(ben, group))["id"]
            with monkeypatch.context() as racing:
                liked, deleted = _together(
                    racing, lambda: _like(asha, group, said),
                    lambda: _delete(ben, group, said), at="_blocked_ids")
            assert _told(deleted) == DONE
            assert liked.status_code == 200 or _told(liked) == GONE
            assert _likers(db, said) == []


@pg_only
def test_like_twice_at_once_is_one_like(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        group = _made_by(db, asha)
        said = _sent(_talk(asha, group))["id"]
        answers = _together(monkeypatch, *[
            lambda: _like(asha, group, said)] * 2, at="_blocked_ids")
        assert [_told(a) for a in answers] == [_liked(True, 1)] * 2
        assert _likers(db, said) == [asha.id]


@pg_only
def test_edit_delete_and_like_are_the_same_on_postgres(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        for same in (
                test_edit_delete_and_like_are_for_members_and_nobody_else_learns_of_it,
                test_edit_delete_and_like_find_only_a_message_they_can_see,
                test_edit_changes_the_words_for_everybody,
                test_edit_and_delete_of_ones_own_message_stop_after_ten_minutes,
                test_edit_after_a_removal_is_closed_to_whoever_was_removed,
                test_delete_by_an_admin_takes_anybodys_at_any_time,
                test_delete_leaves_neither_the_words_nor_the_likes,
                test_like_and_unlike_say_what_is_wanted_so_a_retry_changes_nothing,
                test_like_and_a_block_reveal_nothing_to_the_blocked):
            same(db)
            main._RATE_STORES.clear()
