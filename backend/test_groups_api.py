"""Group chats over the API: who may see one, and what each person may do in it.

The first section is the gate every group route goes through (_group_for). What
it has to hold: somebody outside a group cannot tell it from a group that never
existed, whatever the reason they are outside, and a decision taken under the
group's lock never rests on a membership read before it.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys
import threading
import time
import uuid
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
            (main.ConnectProfile.user_email, emails),
            (main.User.id, ids)):
        key = func.lower(column) if values is emails else column
        db.query(column.class_).filter(key.in_(values)).delete(
            synchronize_session=False)
    db.commit()
    main._TOKEN_VERSIONS.clear()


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
        for need in ("member", "admin", "invited"):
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
        for need in ("member", "admin", "invited"):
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
        for status, needs in (("active", ("member", "admin")),
                              ("invited", ("invited",))):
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
                         (invited, "invited")):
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
