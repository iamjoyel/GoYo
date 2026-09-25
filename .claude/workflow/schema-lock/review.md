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

## Round 2: startup seeding under the lock (`afae75f`)

`seed_data()` and `backfill_coin_economy()` now run under the same lock.

Race reproduction: the schema already exists, the seed tables are empty and
there are 30 Active users with no wallets. Each round, 4 interpreters import
`main` at once; 5 rounds.
- Before: **13 of 20 workers died** on `UniqueViolation` over
  `ix_user_coins_user_email`. The vault's `total_minted` was 3100, 3200, 3000,
  3000 and 2900, against 3000 expected.
  - Over-mint: `_get_coin_row` returns a wallet another worker just created,
    and the backfill mints for that user anyway.
  - Under-mint: two mints read the vault before either writes (lost update).
- After: **0 of 20 died**, and every round minted exactly 3000. The
  empty-database table race also stayed clean: **0 of 12 died**.
- Red first: the new `test_startup_seeding_runs_under_the_lock` failed, naming
  `main.py:9591 seed_data()` and `main.py:9592 backfill_coin_economy()`.
- CI file list: **719 passed, 1 skipped**.

`/code-review high` on `afae75f`:

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 1 | Major (pre-existing) | `main.py:2176` / `:1829`: signup mints 100 into the vault but creates no `UserCoin` row. The backfill reads "no wallet" as "never minted", so a user who never loads Explore (where `/progress` creates the wallet) before the next deploy gets minted twice. | **Deferred**, pending user sign-off: this is a coin-integrity fix outside this change. |
| 2 | Major (pre-existing) | `main.py:4979`: `_mint_signup_coins` and the other vault writes are an unlocked read-modify-write. Two signups on different workers lose 100 coins, and the tamper seal stays valid. The startup lock only covers the boot-time instance. | **Deferred**, same reason. The fix is `SELECT ... FOR UPDATE` on `GlobalVault`. |
| 3 | Minor | `main.py:1103`: the 60s `lock_timeout` was sized for DDL. The backfill grows with the user count, and a waiter that times out runs the backfill unserialised. | Accepted for now: the closed test has few users. Revisit together with 4. |
| 4 | Minor | `main.py:9580`: the backfill runs N+1 queries while holding the lock. | Deferred with 1–2; one anti-join query would fix it. |
| 5 | Nit | The comment and fallback log described only schema DDL. | **Fixed**: the comment now covers seeding and the backfill, and says to audit the vault if the fallback fires. The log reads "starting up unserialised". |
