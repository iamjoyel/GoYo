"""One account per address, whatever its case: ux_users_email_lower.

Follow-up to the case-twin fix (iamjoyel/GoYo#109, owner report 2026-11-25).
Two legacy users rows could hold "Case@x" and "case@x"; the code now keeps
such a pair apart, and case_collision_check.py found none in production on
2026-11-25. This index makes the database refuse a new pair outright, so the
acquisition check (_claim_address) is no longer the only thing in the way.

What these tests pin:
  * the index is created by the ordinary startup migration, on a fresh
    database and on one built before it existed;
  * a variant in case or surrounding spaces is refused by the database;
  * a database that already holds a pair still starts: the index is skipped
    with a log line that names the check to run, nothing else is skipped, and
    the next start after the pair is resolved creates it.
"""
import os
import uuid

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_users_email_index.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import pytest
from sqlalchemy import create_engine, text
from sqlalchemy.exc import IntegrityError

import main


@pytest.fixture(autouse=True)
def _idle_maintenance(monkeypatch):
    monkeypatch.setattr(main, "run_scheduled_maintenance", lambda *a, **k: {})


def _addr(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}@index.test"


def _user(db, email):
    u = main.User(user_name=f"u{uuid.uuid4().hex[:12]}", email=email,
                  role="User", status="Active", joined="Nov 25, 2026")
    db.add(u)
    db.commit()
    return u


def _sqlite_indexes(conn, table):
    return {r[1]: bool(r[2]) for r in conn.execute(text(f"PRAGMA index_list({table})"))}


def test_the_live_schema_has_the_index():
    with main.engine.connect() as conn:
        assert _sqlite_indexes(conn, "users").get(main.USERS_EMAIL_INDEX) is True


@pytest.mark.parametrize("variant", [str.upper, str.title, lambda a: f" {a} "])
def test_a_variant_of_a_held_address_is_refused_by_the_database(variant):
    db = main.SessionLocal()
    try:
        a = _addr("held")
        _user(db, a)
        with pytest.raises(IntegrityError):
            _user(db, variant(a))
        db.rollback()
        # ...and an unrelated address is still fine.
        _user(db, _addr("other"))
    finally:
        db.close()


def test_the_acquisition_check_sees_what_the_index_would_refuse():
    """A legacy row stored with spaces round it is held for the index; the
    check that runs first must say so (a 409), or the insert reaches the
    index and fails as a 500."""
    db = main.SessionLocal()
    try:
        a = _addr("spaced")
        _user(db, f"  {a.upper()} ")
        assert main._address_blockers(db, a) == ["held"]
    finally:
        db.close()


@pytest.fixture
def old_db(tmp_path):
    """A users table from before the index, holding a case pair."""
    eng = create_engine(f"sqlite:///{tmp_path / 'old.db'}")
    with eng.connect() as conn:
        conn.execute(text("CREATE TABLE users (id INTEGER PRIMARY KEY, "
                          "email VARCHAR UNIQUE)"))
        conn.execute(text("INSERT INTO users (id, email) VALUES "
                          "(1, 'Case@pair.test'), (2, 'case@pair.test'), "
                          "(3, 'solo@pair.test')"))
        conn.commit()
    yield eng
    eng.dispose()


def test_a_database_holding_a_pair_still_starts_and_says_what_to_run(old_db, capsys):
    with old_db.connect() as conn:
        assert main._create_users_email_index(conn) is False
        assert main.USERS_EMAIL_INDEX not in _sqlite_indexes(conn, "users")
        # The connection is still usable: the failure was rolled back.
        assert conn.execute(text("SELECT count(*) FROM users")).scalar() == 3
    out = capsys.readouterr().out
    assert main.USERS_EMAIL_INDEX in out and "case_collision_check.py" in out


def test_the_index_arrives_once_the_pair_is_resolved(old_db):
    with old_db.connect() as conn:
        assert main._create_users_email_index(conn) is False
        conn.execute(text("UPDATE users SET email = 'case+legacy@pair.test' WHERE id = 1"))
        conn.commit()
        assert main._create_users_email_index(conn) is True
        assert _sqlite_indexes(conn, "users")[main.USERS_EMAIL_INDEX] is True
        assert main._create_users_email_index(conn) is True     # a no-op again


def test_the_startup_migration_creates_it(tmp_path):
    """Through _run_additive_migrations itself, not only the helper: a users
    table without the index gains it on the next start."""
    eng = create_engine(f"sqlite:///{tmp_path / 'fresh.db'}")
    main.Base.metadata.create_all(bind=eng)
    with eng.connect() as conn:
        conn.execute(text(f"DROP INDEX IF EXISTS {main.USERS_EMAIL_INDEX}"))
        conn.commit()
        main._run_additive_migrations(conn, True)
        assert _sqlite_indexes(conn, "users").get(main.USERS_EMAIL_INDEX) is True
    eng.dispose()
