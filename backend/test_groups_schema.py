"""The tables of group chat and of shared trips: what the database itself refuses,
and what it does when an account goes.

What these hold, on SQLite and, in CI, on Postgres too:
  * the tables exist with the unique rules the routes rely on: a retried
    create or send never makes a second row, and one person has one membership;
  * deleting an account takes its memberships and likes with it, and leaves other
    people's groups and messages standing with nobody named as the sender, or
    in a line such as "joined";
  * erasing a group does not erase what was counted against the daily limits;
  * a shared trip goes with the account that shared it, and the messages that
    carried it stand;
  * people are named by users.id only, never by address;
  * a database from before groups, or from between groups and shared trips, gains
    the tables and columns it lacks when the app starts, and starting again
    changes nothing.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import re
import sys
import uuid

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_groups_schema.db")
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
from sqlalchemy import create_engine, event, inspect, text  # noqa: E402
from sqlalchemy.exc import IntegrityError  # noqa: E402
from sqlalchemy.orm import sessionmaker  # noqa: E402
from sqlalchemy.pool import StaticPool  # noqa: E402

_PG = os.getenv("GOYO_TEST_POSTGRES_URL")
NOW = "2026-12-23 10:00:00"
GROUP_TABLES = ("connect_groups", "connect_group_members", "connect_group_keys",
                "connect_group_messages", "connect_group_message_likes",
                "connect_group_actions")
TRIP_TABLES = ("shared_trips", "shared_trip_targets", "shared_trip_links",
               "shared_trip_link_openers")
# Both kinds of message, and how each says which trip it carries.
CARRIERS = ("connect_messages", "connect_group_messages")


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(params=["sqlite", pytest.param("postgres", marks=pytest.mark.skipif(
    not _PG, reason="needs a throwaway Postgres in GOYO_TEST_POSTGRES_URL"))])
def engine(request):
    """An empty database nothing else uses, with every table the app has."""
    schema = f"groups_{uuid.uuid4().hex[:8]}"
    if request.param == "sqlite":
        eng = create_engine("sqlite://", poolclass=StaticPool,
                            connect_args={"check_same_thread": False})

        # SQLite follows foreign keys only when asked. The app does not ask, so
        # this shows the rules are written right, not that SQLite applies them.
        @event.listens_for(eng, "connect")
        def _enforce(dbapi_conn, _record):
            dbapi_conn.execute("PRAGMA foreign_keys=ON")
    else:
        admin = create_engine(_PG)
        with admin.begin() as conn:
            conn.execute(text(f"CREATE SCHEMA {schema}"))
        eng = create_engine(_PG, connect_args={"options": f"-csearch_path={schema}"})
    main.Base.metadata.create_all(eng)
    yield eng
    eng.dispose()
    if request.param == "postgres":
        with admin.begin() as conn:
            # A session a test left open would hold this up for ever: fail instead.
            conn.execute(text("SET LOCAL lock_timeout = '10s'"))
            conn.execute(text(f"DROP SCHEMA {schema} CASCADE"))
        admin.dispose()


@pytest.fixture
def db(engine):
    with sessionmaker(bind=engine)() as session:
        yield session


def _user(db):
    name = uuid.uuid4().hex
    user = main.User(user_name=name, email=f"{name}@groups.test", role="User",
                     status="Active")
    db.add(user)
    db.flush()
    return user.id


def _group(db, creator, **extra):
    group = main.ConnectGroup(**{**dict(
        ref=uuid.uuid4().hex, client_id=uuid.uuid4().hex, name="Skye in May",
        created_by_id=creator, name_set_by_id=creator, photo_set_by_id=creator,
        created_at=NOW), **extra})
    db.add(group)
    db.flush()
    return group


def _message(db, group, sender, **extra):
    message = main.ConnectGroupMessage(**{**dict(
        group_id=group.id, sender_id=sender, kind="text", text="sealed",
        encrypted=True, key_version=1, client_id=uuid.uuid4().hex,
        created_at=NOW), **extra})
    db.add(message)
    db.flush()
    return message


def _member(db, group, user, **extra):
    member = main.ConnectGroupMember(**{**dict(
        group_id=group.id, user_id=user, role="member", status="active"), **extra})
    db.add(member)
    db.flush()
    return member


def _match(db):
    match = main.ConnectMatch(user_a=f"a{uuid.uuid4().hex}@groups.test",
                              user_b=f"b{uuid.uuid4().hex}@groups.test",
                              created_at=NOW)
    db.add(match)
    db.flush()
    return match


def _trip(db, owner, **extra):
    trip = main.SharedTrip(**{**dict(
        ref=uuid.uuid4().hex, client_id=uuid.uuid4().hex, owner_id=owner,
        title="Skye in May", days=3, copy_json="{}", created_at=NOW), **extra})
    db.add(trip)
    db.flush()
    return trip


def _target(db, trip, **extra):
    target = main.SharedTripTarget(**{**dict(
        shared_trip_id=trip.id, message_id=1), **extra})
    db.add(target)
    db.flush()
    return target


def _foreign_keys(engine, tables=GROUP_TABLES):
    return {(table, fk["constrained_columns"][0]):
            (fk["referred_table"], fk["referred_columns"][0],
             fk["options"].get("ondelete"))
            for table in tables
            for fk in inspect(engine).get_foreign_keys(table)}


def _indexed(engine, table):
    """The columns of every index, the ones a unique rule makes included."""
    insp = inspect(engine)
    return {tuple(ix["column_names"]) for ix in
            insp.get_indexes(table) + insp.get_unique_constraints(table)}


# ── What is there ────────────────────────────────────────────────────────────

def test_the_running_database_has_the_tables_and_the_report_column():
    insp = inspect(main.engine)
    assert set(GROUP_TABLES + TRIP_TABLES) <= set(insp.get_table_names())
    assert "group_id" in {c["name"] for c in insp.get_columns("safety_reports")}
    for table in CARRIERS:
        assert "shared_trip_id" in {c["name"] for c in insp.get_columns(table)}


def test_each_link_says_what_happens_when_its_target_goes(engine):
    """Exact, so a link added later has to say so here. first_message_id and
    reply_to_id are missing on purpose: the first may name a message nobody has
    sent yet, the second outlives the message it quotes."""
    user, group = ("users", "id"), ("connect_groups", "id")
    assert _foreign_keys(engine) == {
        ("connect_groups", "created_by_id"): (*user, "SET NULL"),
        ("connect_groups", "name_set_by_id"): (*user, "SET NULL"),
        ("connect_groups", "photo_set_by_id"): (*user, "SET NULL"),
        ("connect_group_members", "group_id"): (*group, "CASCADE"),
        ("connect_group_members", "user_id"): (*user, "CASCADE"),
        ("connect_group_members", "invited_by_id"): (*user, "SET NULL"),
        ("connect_group_keys", "group_id"): (*group, "CASCADE"),
        ("connect_group_messages", "group_id"): (*group, "CASCADE"),
        ("connect_group_messages", "sender_id"): (*user, "SET NULL"),
        ("connect_group_messages", "subject_id"): (*user, "SET NULL"),
        ("connect_group_message_likes", "message_id"):
            ("connect_group_messages", "id", "CASCADE"),
        ("connect_group_message_likes", "user_id"): (*user, "CASCADE"),
        ("connect_group_actions", "user_id"): (*user, "CASCADE"),
    }


def test_each_link_of_a_shared_trip_says_what_happens_too(engine):
    """Exact, like the one above. Missing on purpose: cover_place_id, message_id
    and the two messages' shared_trip_id, which may name something now gone."""
    assert _foreign_keys(engine, TRIP_TABLES + CARRIERS[:1]) == {
        ("shared_trips", "owner_id"): ("users", "id", "CASCADE"),
        ("shared_trip_targets", "shared_trip_id"): ("shared_trips", "id", "CASCADE"),
        ("shared_trip_targets", "match_id"): ("connect_matches", "id", "CASCADE"),
        ("shared_trip_targets", "group_id"): ("connect_groups", "id", "CASCADE"),
        ("shared_trip_links", "shared_trip_id"): ("shared_trips", "id", "CASCADE"),
        ("shared_trip_link_openers", "link_id"):
            ("shared_trip_links", "id", "CASCADE"),
        ("shared_trip_link_openers", "user_id"): ("users", "id", "CASCADE"),
    }


def test_shared_trips_have_the_indexes_their_lookups_need_and_no_more(engine):
    assert _indexed(engine, "shared_trips") == {
        ("ref",),                               # opening one
        ("owner_id", "client_id")}              # a retry; an account's, when erased
    assert _indexed(engine, "shared_trip_targets") == {
        ("shared_trip_id",),                    # where one trip went
        ("match_id", "shared_trip_id"),         # the cards in a chat; a chat erased
        ("group_id", "shared_trip_id")}         # the same for a group
    assert _indexed(engine, "shared_trip_links") == {
        ("shared_trip_id",),                    # the one link of a trip
        ("token",)}                             # opening one
    assert _indexed(engine, "shared_trip_link_openers") == {
        ("link_id", "user_id"),                 # once each; a link's, when erased
        ("user_id",)}                           # an account's, when erased
    # The way is always from the message to its trip, by the trip's own number.
    for table in CARRIERS:
        assert not [ix for ix in _indexed(engine, table) if "shared_trip_id" in ix]


def test_the_newest_messages_of_one_group_have_an_index(engine):
    assert ["group_id", "id"] in [
        ix["column_names"] for ix in inspect(engine).get_indexes("connect_group_messages")]


def test_counting_one_persons_day_has_an_index(engine):
    assert ["user_id", "kind", "created_at"] in [
        ix["column_names"] for ix in inspect(engine).get_indexes("connect_group_actions")]


def test_a_counted_action_never_says_which_group_or_whom():
    """Only who, what and when, and the phone's own id for a group it made."""
    assert {c.name for c in main.ConnectGroupAction.__table__.columns} == {
        "id", "user_id", "kind", "created_at", "client_id"}


def test_no_group_column_is_named_like_an_address():
    # The pattern test_account_ownership.py uses, on every column whatever its type.
    address = re.compile(
        r"email|_by$|^actor$|^user_[ab]$|^target$|assigned_to|uploaded_by")
    tables = main.Base.metadata.tables
    named = [f"{t}.{c.name}" for t in GROUP_TABLES + TRIP_TABLES
             for c in tables[t].columns if address.search(c.name)]
    assert not named, "groups and shared trips name people by users.id only"


# ── What it refuses ──────────────────────────────────────────────────────────

def test_a_group_ref_names_one_group(db):
    me, other = _user(db), _user(db)
    _group(db, me, ref="same")
    with pytest.raises(IntegrityError):
        _group(db, other, ref="same")


def test_a_retried_create_makes_no_second_group(db):
    me, other = _user(db), _user(db)
    _group(db, me, client_id="retry")
    _group(db, other, client_id="retry")      # another phone may pick the same id
    with pytest.raises(IntegrityError):
        _group(db, me, client_id="retry")


def test_one_person_has_one_membership_per_group(db):
    me = _user(db)
    group = _group(db, me)
    _member(db, group, me)
    _member(db, _group(db, me), me)
    with pytest.raises(IntegrityError):
        _member(db, group, me, status="invited")


def test_a_key_version_has_one_key(db):
    group = _group(db, _user(db))
    for version in (1, 2):
        db.add(main.ConnectGroupKey(group_id=group.id, version=version,
                                    wrapped_key="k", created_at=NOW))
    db.flush()
    db.add(main.ConnectGroupKey(group_id=group.id, version=2, wrapped_key="other",
                                created_at=NOW))
    with pytest.raises(IntegrityError):
        db.flush()


def test_a_retried_send_posts_once_and_system_lines_never_collide(db):
    me, other = _user(db), _user(db)
    group = _group(db, me)
    for _ in range(2):       # nobody sent these, so there is no retry id to compare
        _message(db, group, None, kind="system", client_id=None, encrypted=False)
    _message(db, group, me, client_id="retry")
    _message(db, group, other, client_id="retry")
    with pytest.raises(IntegrityError):
        _message(db, group, me, client_id="retry")


def test_one_person_likes_a_message_once(db):
    me = _user(db)
    message = _message(db, _group(db, me), me)
    db.add(main.ConnectGroupMessageLike(message_id=message.id, user_id=me, created_at=NOW))
    db.flush()
    db.add(main.ConnectGroupMessageLike(message_id=message.id, user_id=me, created_at=NOW))
    with pytest.raises(IntegrityError):
        db.flush()


def test_a_trip_ref_names_one_trip(db):
    me, other = _user(db), _user(db)
    _trip(db, me, ref="same")
    with pytest.raises(IntegrityError):
        _trip(db, other, ref="same")


def test_a_retried_share_makes_no_second_trip(db):
    me, other = _user(db), _user(db)
    _trip(db, me, client_id="retry")
    _trip(db, other, client_id="retry")       # another phone may pick the same id
    with pytest.raises(IntegrityError):
        _trip(db, me, client_id="retry")


def test_a_target_is_one_chat_or_one_group_and_never_both_or_neither(db):
    me = _user(db)
    trip, match, group = _trip(db, me), _match(db), _group(db, me)
    db.commit()
    trip_id, chat, crowd = trip.id, match.id, group.id
    insert = main.SharedTripTarget.__table__.insert()
    for where in ({"match_id": chat}, {"group_id": crowd}):
        db.execute(insert.values(shared_trip_id=trip_id, message_id=1, **where))
    db.commit()
    for where in ({}, {"match_id": chat, "group_id": crowd}):
        with pytest.raises(IntegrityError) as refused:
            db.execute(insert.values(shared_trip_id=trip_id, message_id=1, **where))
        db.rollback()
        assert "_shared_trip_target_one" in str(refused.value.orig)


@pytest.mark.parametrize("where", ["match_id", "group_id"])
def test_one_share_goes_to_a_chat_or_group_once(db, where):
    me = _user(db)
    here, there = [(_match(db) if where == "match_id" else _group(db, me)).id
                   for _ in range(2)]
    trip = _trip(db, me)
    _target(db, trip, **{where: here})
    _target(db, trip, **{where: there})
    _target(db, _trip(db, me), **{where: here})      # shared again, later
    with pytest.raises(IntegrityError):
        _target(db, trip, **{where: here, "message_id": 2})


def test_the_columns_the_rules_stand_on_are_never_empty(db):
    """Two NULLs are never equal, so a row without one of these would slip past
    the unique rule meant to stop it."""
    me, other = _user(db), _user(db)
    group = _group(db, me)
    message = _message(db, group, me)
    trip, match = _trip(db, me), _match(db)
    db.commit()
    may_be_empty = (main.SharedTripTarget, "match_id")   # it can be a group's
    rows = {
        main.ConnectGroupMember: dict(group_id=group.id, user_id=other,
                                      role="member", status="invited"),
        main.ConnectGroupKey: dict(group_id=group.id, version=1, wrapped_key="k"),
        main.ConnectGroupMessage: dict(group_id=group.id, kind="text"),
        main.ConnectGroupMessageLike: dict(message_id=message.id, user_id=other),
        main.ConnectGroupAction: dict(user_id=me, kind="invite", created_at=NOW),
        main.SharedTrip: dict(ref="r", client_id="c", owner_id=me, title="Skye",
                              days=3, copy_json="{}"),
        main.SharedTripTarget: dict(shared_trip_id=trip.id, match_id=match.id,
                                    message_id=1),
    }
    for model, row in rows.items():
        table = model.__table__
        db.execute(table.insert().values(**row))       # whole, it is accepted
        db.rollback()
        for column in row:
            if (model, column) == may_be_empty:
                continue
            with pytest.raises(IntegrityError) as refused:
                db.execute(table.insert().values(**{**row, column: None}))
            db.rollback()
            said = str(refused.value.orig)
            assert re.search("not.null", said, re.I) and column in said, (
                table.name, column, said)


def test_a_new_row_starts_with_the_values_the_rules_count_from(db):
    me = _user(db)
    group = _group(db, me)
    member = _member(db, group, me)
    db.commit()
    assert group.key_version == 1 and group.closed_at is None
    assert member.declines == 0 and member.muted is False


# ── When something goes ──────────────────────────────────────────────────────

def test_a_deleted_account_leaves_the_group_and_its_messages_standing(db):
    gone, stays = _user(db), _user(db)
    group = _group(db, gone)
    _member(db, group, gone, role="admin")
    _member(db, group, stays, invited_by_id=gone)
    theirs, mine = _message(db, group, gone), _message(db, group, stays)
    joined = _message(db, group, None, kind="system", text="joined",
                      subject_id=gone, encrypted=False, client_id=None)
    for who in (gone, stays):
        db.add(main.ConnectGroupMessageLike(message_id=mine.id, user_id=who,
                                            created_at=NOW))
        db.add(main.ConnectGroupAction(user_id=who, kind="invite", created_at=NOW))
    db.commit()
    group_id, theirs_id, mine_id = group.id, theirs.id, mine.id
    joined_id = joined.id

    db.execute(text("DELETE FROM users WHERE id = :i"), {"i": gone})
    db.commit()
    db.expire_all()

    left = db.query(main.ConnectGroupMember).one()
    assert (left.user_id, left.invited_by_id) == (stays, None)
    assert [like.user_id for like in db.query(main.ConnectGroupMessageLike)] == [stays]
    assert db.get(main.ConnectGroupMessage, theirs_id).sender_id is None
    assert db.get(main.ConnectGroupMessage, mine_id).sender_id == stays
    line = db.get(main.ConnectGroupMessage, joined_id)
    assert (line.text, line.subject_id) == ("joined", None)
    assert [a.user_id for a in db.query(main.ConnectGroupAction)] == [stays]
    group = db.get(main.ConnectGroup, group_id)
    assert (group.created_by_id, group.name_set_by_id, group.photo_set_by_id) == (
        None, None, None)


def test_an_erased_group_takes_everything_in_it_but_not_the_daily_count(db):
    me = _user(db)
    group = _group(db, me)
    _member(db, group, me)
    message = _message(db, group, me)
    db.add(main.ConnectGroupKey(group_id=group.id, version=1, wrapped_key="k",
                                created_at=NOW))
    db.add(main.ConnectGroupMessageLike(message_id=message.id, user_id=me, created_at=NOW))
    db.add(main.ConnectGroupAction(user_id=me, kind="create", created_at=NOW))
    db.commit()

    db.execute(text("DELETE FROM connect_groups"))
    db.commit()

    # Making a group, inviting and leaving would otherwise reset the limits.
    for table in GROUP_TABLES:
        left = db.execute(text(f"SELECT count(*) FROM {table}")).scalar()
        assert left == (1 if table == "connect_group_actions" else 0), table


def _share_everywhere(db, owner, group, match):
    """One trip in a chat and in a group: its id, and its two messages."""
    trip = _trip(db, owner)
    direct = main.ConnectMessage(match_id=match.id, text="sealed", created_at=NOW,
                                 shared_trip_id=trip.id)
    db.add(direct)
    in_group = _message(db, group, owner, shared_trip_id=trip.id)
    db.flush()
    _target(db, trip, match_id=match.id, message_id=direct.id)
    _target(db, trip, group_id=group.id, message_id=in_group.id)
    db.commit()
    return trip.id, direct.id, in_group.id


def test_an_erased_account_takes_its_shared_trips_but_not_the_messages(db):
    gone, stays = _user(db), _user(db)
    group, match = _group(db, stays), _match(db)
    trip, direct, in_group = _share_everywhere(db, gone, group, match)
    kept, *_ = _share_everywhere(db, stays, group, match)

    db.execute(text("DELETE FROM users WHERE id = :i"), {"i": gone})
    db.commit()
    db.expire_all()

    assert [t.id for t in db.query(main.SharedTrip)] == [kept]
    assert {t.shared_trip_id for t in db.query(main.SharedTripTarget)} == {kept}
    # They still say that there was a trip, so a card can say it is gone.
    assert db.get(main.ConnectMessage, direct).shared_trip_id == trip
    left = db.get(main.ConnectGroupMessage, in_group)
    assert (left.shared_trip_id, left.sender_id) == (trip, None)


@pytest.mark.parametrize("table, left", [("connect_groups", "match_id"),
                                         ("connect_matches", "group_id")])
def test_an_erased_chat_or_group_takes_its_own_share_only(db, table, left):
    me = _user(db)
    trip, *_ = _share_everywhere(db, me, _group(db, me), _match(db))
    db.execute(text(f"DELETE FROM {table}"))
    db.commit()
    target = db.query(main.SharedTripTarget).one()
    assert target.shared_trip_id == trip and getattr(target, left) is not None
    assert db.query(main.SharedTrip).one().id == trip


def test_a_trips_number_is_never_given_to_another(db):
    """A message keeps the number of a trip that is gone. SQLite would give the
    highest one out again, and the message would then show somebody else's."""
    me = _user(db)
    trip = _trip(db, me)
    gone = trip.id
    db.delete(trip)
    db.commit()
    assert _trip(db, me).id != gone


# ── The deploy: an old database meets this code ──────────────────────────────

def _start_up(engine):
    """What main.py does to a database when it is imported."""
    main.Base.metadata.create_all(engine)
    with engine.connect() as conn:
        main._apply_additive_columns(conn, engine.dialect.name == "sqlite",
                                     main._LATE_ADDITIVE_COLUMNS)


def test_a_database_from_before_groups_is_upgraded_in_place(engine, capsys):
    def shape():
        insp = inspect(engine)
        return ({c["name"] for c in insp.get_columns("safety_reports")},
                {ix["name"] for ix in insp.get_indexes("safety_reports")},
                {c["name"] for c in insp.get_columns("connect_messages")})

    fresh = shape()
    assert "group_id" in fresh[0] and "shared_trip_id" in fresh[2]
    with engine.connect() as conn:
        for table in reversed(GROUP_TABLES + TRIP_TABLES):
            conn.execute(text(f"DROP TABLE {table}"))
        conn.execute(text("ALTER TABLE safety_reports DROP COLUMN group_id"))
        conn.execute(text(
            "ALTER TABLE connect_messages DROP COLUMN shared_trip_id"))
        conn.execute(text("INSERT INTO safety_reports (source, reason) "
                          "VALUES ('connect', 'spam')"))
        conn.commit()
    assert "group_id" not in shape()[0] and "shared_trip_id" not in shape()[2]
    assert not set(GROUP_TABLES + TRIP_TABLES) & set(inspect(engine).get_table_names())

    for _start in range(2):
        _start_up(engine)
        # Its indexes too: one only a new database had would leave production
        # scanning the table while every test here ran on the index.
        assert shape() == fresh
        assert set(GROUP_TABLES + TRIP_TABLES) <= set(
            inspect(engine).get_table_names())
        with engine.connect() as conn:
            assert conn.execute(text("SELECT reason, group_id FROM safety_reports")
                                ).all() == [("spam", None)]
    # The migration prints a failure and carries on, so silence is the proof.
    assert "[schema]" not in capsys.readouterr().out


def test_a_database_with_groups_but_no_shared_trips_is_upgraded_in_place(
        engine, capsys):
    """The tables of the first release of groups are there already, so
    create_all passes them by and the column has to be added to both."""
    def shape():
        insp = inspect(engine)
        return {table: ({c["name"]: (str(c["type"]), c["nullable"], c["default"])
                         for c in insp.get_columns(table) if c["name"] != "id"},
                        _indexed(engine, table), _foreign_keys(engine, [table]))
                for table in TRIP_TABLES + CARRIERS}

    fresh = shape()
    with engine.connect() as conn:
        for table in reversed(TRIP_TABLES):
            conn.execute(text(f"DROP TABLE {table}"))
        for table in CARRIERS:
            conn.execute(text(f"ALTER TABLE {table} DROP COLUMN shared_trip_id"))
        conn.execute(text("INSERT INTO connect_groups (id, ref, key_version) "
                          "VALUES (1, 'g', 1)"))
        conn.execute(text("INSERT INTO connect_group_messages "
                          "(group_id, kind, text) VALUES (1, 'text', 'before')"))
        conn.execute(text("INSERT INTO connect_messages (match_id, text) "
                          "VALUES (1, 'before')"))
        conn.commit()
    assert not set(TRIP_TABLES) & set(inspect(engine).get_table_names())

    for _start_again in range(2):
        _start_up(engine)
        assert shape() == fresh
        with sessionmaker(bind=engine)() as session:
            for model in (main.ConnectMessage, main.ConnectGroupMessage):
                row = session.query(model).one()
                assert (row.text, row.shared_trip_id) == ("before", None)
    assert "[schema]" not in capsys.readouterr().out
