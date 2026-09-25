# Schema-setup lock — review

`/code-review medium` on `02dd060` (fix commit): **no findings**.

| Severity | Count | Outcome |
|----------|-------|---------|
| Critical | 0 | — |
| Major    | 0 | — |
| Minor    | 0 | — |
| Nit      | 1 | fixed: the `main.py` comment claimed a transaction-mode pooler would break the lock; a transaction-scoped lock holds there too (found while writing design.md) |

## Verification
- Baseline (before): CI file list on SQLite, **714 passed**.
- After: same list plus `test_schema_lock.py`, **718 passed, 1 skipped**. The
  skip is the real-Postgres test, which needs `GOYO_TEST_POSTGRES_URL`.
- Red first: `test_schema_lock.py` had 4 failures (`AttributeError`, helpers
  missing) before the change.
- Real Postgres 16 (binaries from the `pgserver` wheel, run from the
  scratchpad):
  - `test_schema_lock.py` with `GOYO_TEST_POSTGRES_URL` set: **5 passed**. The
    second worker blocks until the first releases.
  - Race reproduction: 4 fresh interpreters importing `main` at once against
    an empty database, per round.
    - Old `main.py`: **9 of 12 workers died** on
      `UniqueViolation ... pg_class_relname_nsp_index`, the production error.
    - New `main.py`: **0 of 32 died**, and no `[schema] could not take the
      schema lock` fallback message was printed.

## Follow-ups (not in this change)
- `seed_data()` and `backfill_coin_economy()` also run in every worker at
  import, with no lock around them.
