"""The group chat tables: what the database itself refuses, and what it does when
an account goes.

What these hold, on SQLite and, in CI, on Postgres too:
  * the tables exist with the unique rules the routes rely on: a retried
    create or send never makes a second row, and one person has one membership;
  * deleting an account takes its memberships and likes with it, and leaves other
    people's groups and messages standing with nobody named as the sender, or
    in a line such as "joined";
  * erasing a group does not erase what was counted against the daily limits;
  * people are named by users.id only, never by address;
  * a database from before groups gains the tables and safety_reports.group_id
    when the app starts, and starting again changes nothing.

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


def _foreign_keys(engine):
    return {(table, fk["constrained_columns"][0]):
            (fk["referred_table"], fk["referred_columns"][0],
             fk["options"].get("ondelete"))
            for table in GROUP_TABLES
            for fk in inspect(engine).get_foreign_keys(table)}


# ── What is there ────────────────────────────────────────────────────────────

def test_the_running_database_has_the_tables_and_the_report_column():
    insp = inspect(main.engine)
    assert set(GROUP_TABLES) <= set(insp.get_table_names())
    assert "group_id" in {c["name"] for c in insp.get_columns("safety_reports")}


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
    named = [f"{t}.{c.name}" for t in GROUP_TABLES for c in tables[t].columns
             if address.search(c.name)]
    assert not named, "groups name people by users.id only"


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


def test_the_columns_the_rules_stand_on_are_never_empty(db):
    """Two NULLs are never equal, so a row without one of these would slip past
    the unique rule meant to stop it."""
    me, other = _user(db), _user(db)
    group = _group(db, me)
    message = _message(db, group, me)
    db.commit()
    rows = {
        main.ConnectGroupMember: dict(group_id=group.id, user_id=other,
                                      role="member", status="invited"),
        main.ConnectGroupKey: dict(group_id=group.id, version=1, wrapped_key="k"),
        main.ConnectGroupMessage: dict(group_id=group.id, kind="text"),
        main.ConnectGroupMessageLike: dict(message_id=message.id, user_id=other),
        main.ConnectGroupAction: dict(user_id=me, kind="invite", created_at=NOW),
    }
    for model, row in rows.items():
        table = model.__table__
        db.execute(table.insert().values(**row))       # whole, it is accepted
        db.rollback()
        for column in row:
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


# ── The deploy: an old database meets this code ──────────────────────────────

def test_a_database_from_before_groups_is_upgraded_in_place(engine, capsys):
    def shape():
        insp = inspect(engine)
        return ({c["name"] for c in insp.get_columns("safety_reports")},
                {ix["name"] for ix in insp.get_indexes("safety_reports")})

    fresh = shape()
    assert "group_id" in fresh[0]
    with engine.connect() as conn:
        for table in reversed(GROUP_TABLES):
            conn.execute(text(f"DROP TABLE {table}"))
        conn.execute(text("ALTER TABLE safety_reports DROP COLUMN group_id"))
        conn.execute(text("INSERT INTO safety_reports (source, reason) "
                          "VALUES ('connect', 'spam')"))
        conn.commit()
    assert "group_id" not in shape()[0]
    assert not set(GROUP_TABLES) & set(inspect(engine).get_table_names())

    for _start in range(2):
        main.Base.metadata.create_all(engine)
        with engine.connect() as conn:
            main._apply_additive_columns(conn, engine.dialect.name == "sqlite",
                                         main._LATE_ADDITIVE_COLUMNS)
        # Its indexes too: one only a new database had would leave production
        # scanning the table while every test here ran on the index.
        assert shape() == fresh
        assert set(GROUP_TABLES) <= set(inspect(engine).get_table_names())
        with engine.connect() as conn:
            assert conn.execute(text("SELECT reason, group_id FROM safety_reports")
                                ).all() == [("spam", None)]
    # The migration prints a failure and carries on, so silence is the proof.
    assert "[schema]" not in capsys.readouterr().out
