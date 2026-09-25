"""Schema setup must run one worker at a time on Postgres.

Every uvicorn worker imports main.py, and importing main.py runs create_all()
and the guarded ALTER blocks. On 2026-09-24 the deploy that added the
`app_feedback` table had both workers issue its CREATE TABLE at once; the
loser died on

    psycopg2.errors.UniqueViolation: duplicate key value violates unique
    constraint "pg_class_relname_nsp_index" ... (app_feedback_id_seq)

and uvicorn respawned it ("Child process [8] died"). It came back clean that
time because the winner had finished -- but a worker dying on import is the
same shape as the missing-column 502, and it only needs worse timing.

So schema setup takes a Postgres advisory lock. SQLite is untouched: it has no
such lock, and one file behind WAL is already written one writer at a time.

The real-Postgres test runs only when GOYO_TEST_POSTGRES_URL points at a
throwaway database; the rest are hermetic.
"""
import os
import re
import threading
import time
from pathlib import Path

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_schema_lock.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import pytest

import main


class _FakeConn:
    """Stands in for a Postgres connection: records what it was asked to run."""

    def __init__(self, fail_on=None):
        self.statements = []
        self.fail_on = fail_on
        self.committed = False
        self.closed = False

    def execute(self, clause, params=None):
        sql = str(clause)
        self.statements.append((sql, params))
        if self.fail_on and self.fail_on in sql:
            raise RuntimeError("canceling statement due to lock timeout")

    def commit(self):
        self.committed = True

    def close(self):
        self.closed = True


class _FakePostgres:
    class dialect:
        name = "postgresql"

    def __init__(self, conn):
        self.conn = conn

    def connect(self):
        return self.conn


def test_sqlite_takes_no_lock():
    assert main._IS_SQLITE
    held = main._begin_schema_lock(main.engine)
    assert held is None
    main._end_schema_lock(held)   # a no-op, and must not raise


def test_postgres_holds_a_transaction_advisory_lock_until_released():
    conn = _FakeConn()
    held = main._begin_schema_lock(_FakePostgres(conn))

    assert held is conn
    sql = [s for s, _ in conn.statements]
    assert any("lock_timeout" in s for s in sql), (
        "an unbounded wait would hang every worker behind one stuck boot")
    lock = [(s, p) for s, p in conn.statements if "pg_advisory_xact_lock" in s]
    assert lock and lock[0][1] == {"k": main._SCHEMA_LOCK_KEY}
    # Still held: the transaction is open until the schema work is done.
    assert not conn.committed and not conn.closed

    main._end_schema_lock(held)
    assert conn.committed and conn.closed


def test_a_lock_that_cannot_be_taken_degrades_to_unserialised_setup(capsys):
    """Refusing to boot is worse than the race this lock prevents -- the same
    call the additive-column block already makes."""
    conn = _FakeConn(fail_on="pg_advisory_xact_lock")
    held = main._begin_schema_lock(_FakePostgres(conn))

    assert held is None
    assert conn.closed
    assert "schema lock" in capsys.readouterr().out
    main._end_schema_lock(held)


def test_every_create_all_in_main_runs_under_the_lock():
    """A third create_all() added later without the lock would pass every
    other test here and reopen the race on the next new table."""
    lines = Path(main.__file__).read_text(encoding="utf-8").splitlines()
    create_alls = [i for i, line in enumerate(lines)
                   if re.match(r"Base\.metadata\.create_all\(", line)]
    assert len(create_alls) >= 2
    for i in create_alls:
        assert "_begin_schema_lock(" in lines[i - 1], (
            f"main.py:{i + 1} runs create_all() without taking the schema lock")
    begins = sum("_begin_schema_lock(engine)" in line for line in lines)
    ends = sum("_end_schema_lock(" in line and "def " not in line
               for line in lines)
    assert begins == ends == len(create_alls)


@pytest.mark.skipif(not os.getenv("GOYO_TEST_POSTGRES_URL"),
                    reason="needs a throwaway Postgres in GOYO_TEST_POSTGRES_URL")
def test_a_second_worker_waits_for_the_first_on_real_postgres():
    from sqlalchemy import create_engine

    pg = create_engine(os.environ["GOYO_TEST_POSTGRES_URL"])
    try:
        first = main._begin_schema_lock(pg)
        assert first is not None
        order = []

        def second_worker():
            held = main._begin_schema_lock(pg)
            order.append("second acquired")
            main._end_schema_lock(held)

        t = threading.Thread(target=second_worker)
        t.start()
        time.sleep(1.0)
        order.append("first released")
        main._end_schema_lock(first)
        t.join(timeout=30)

        assert order == ["first released", "second acquired"]
    finally:
        pg.dispose()
