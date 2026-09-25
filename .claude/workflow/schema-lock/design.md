# Schema-setup lock — design

Hotfix path (phases 2, 5, 6, 7), so this was written after the fix.

## Problem
Every uvicorn worker imports `main.py`, and importing it runs `create_all()`
and the guarded ALTER blocks. On 2026-09-24 the deploy that added `app_feedback`
had both production workers issue its CREATE TABLE at once. The loser died on
`psycopg2.errors.UniqueViolation ... pg_class_relname_nsp_index` (the table's
`_id_seq`) and uvicorn respawned it. It recovered only because the winner had
already finished. With worse timing a worker dies on import, which is the same
failure shape as the 502 from the earlier missing-column outage.

## Approach
Both schema sections in `main.py` (`create_all` + index/additive-column block
at ~1125, and `create_all` + connect-column block at ~7100) take
`pg_advisory_xact_lock(0x476F596F)` first, on a dedicated connection whose
transaction stays open until the section finishes. Every other worker waits
its turn and then finds the tables already there.

- **Transaction-level, not `pg_advisory_lock`.** The DDL runs on other pooled
  connections. A session lock whose unlock was lost would survive the
  connection's return to SQLAlchemy's pool and stall every later boot. A
  transaction lock is always released: on commit, on the pool's
  rollback-on-return, or when the server drops a dead worker.
- **Bounded:** `SET LOCAL lock_timeout = '60s'`. If the lock cannot be taken,
  the worker prints `[schema] could not take the schema lock` and sets up
  unserialised, as before the fix. Refusing to boot would be an outage.
- **Explicit begin/end calls, not a `with` block,** so ~200 existing lines keep
  their indentation. If a section raises, the import fails and the process
  exits, which releases the lock server-side.

Rejected: a single `with engine.begin()` holding the xact lock around
`create_all`. The additive-column block commits per column on purpose (after
the 2026-09-12 deadlock), and the first commit would drop the lock.
Rejected: a separate one-shot migration step in the container entrypoint. It
is the right long-term home (Alembic), but it changes the deploy rather than
fixing the race.

## Scope
In: both module-level schema sections in `backend/main.py`; SQLite untouched.
Out: Alembic.

Added later, in round 2: `seed_data()` and `backfill_coin_economy()` at the
bottom of `main.py` now run under the same lock (see review.md).

## Touched surfaces
backend only: `backend/main.py`, `backend/test_schema_lock.py`,
`.github/workflows/ci-backend.yml` (new test added to the CI list).

## Data & API changes
None. No schema, endpoint or response change.

## Risks & unknowns
- Pooler mode: production uses the Supabase **session** pooler. Because the
  lock is transaction-scoped, it would also hold in transaction mode, where a
  session lock would not.
- An `idle_in_transaction_session_timeout` shorter than schema setup would kill
  the lock connection early. That releases the lock, so the result is the
  pre-fix behaviour, not an outage.
