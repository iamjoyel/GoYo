# Coin vault races — plan

Worktree: `.claude/worktrees/eloquent-einstein-5434e5`, fast-forwarded to
`main` @ `86dc79e`. Baseline at that tree: CI file list **719 passed, 1
skipped** (recorded in schema-lock/review.md). The skip is the
`GOYO_TEST_POSTGRES_URL`-gated test.

Test command (from `backend/`):
`GOYO_DATABASE_URL=sqlite:///./_ci.db GOYO_SEED_SAMPLE=0 python -m pytest <CI list> -q`
Real Postgres: the scratch pgserver binaries on :54329, with
`GOYO_TEST_POSTGRES_URL=postgresql+psycopg2://postgres@localhost:54329/goyo_coins`.

### Task 1 — failing tests
- **Files:** `backend/test_coin_races.py` (new), `.github/workflows/ci-backend.yml`
  (add it after `test_schema_lock.py`).
- **Change:** hermetic SQLite tests:
  1. With the `coin_model` flag set, `backfill_coin_economy()` does not mint
     for an Active user who has no wallet.
  2. `_credit_wallet_from_vault(..., referral=ref)` marks the referral rewarded,
     and an already-rewarded referral pays nothing.
  3. `_sync_coins` on a settled wallet writes nothing (salt unchanged).

  Postgres tests, gated on `GOYO_TEST_POSTGRES_URL`, each with 6–8 threads on
  their own sessions: concurrent mints (no lost update); concurrent credits to
  one wallet (conservation); concurrent `_sync_coins` for one user (level paid
  once); concurrent `_settle_referrals` (paid once); concurrent
  `_restore_account` (wallet returned once). Every test asserts
  `total_minted == vault + Σ wallets` and that the vault seal verifies.
- **Verify:** pytest on the file → the SQLite tests fail; the Postgres tests
  fail on `86dc79e`.
- **Done when:** failures are recorded.

### Task 2 — the coin lock
- **Files:** `backend/main.py` near `_get_vault` (~4973).
- **Change:** `_lock_vault(db)`:
  `db.query(GlobalVault).order_by(GlobalVault.id).with_for_update().populate_existing().first()`,
  creating via `_get_vault` if there is none, then re-locking. Split
  `_vault_deposit` into `_deposit_into(v, amount)` plus the committing wrapper,
  which uses `_lock_vault`.
- **Verify:** `python -m py_compile main.py`.

### Task 3 — minting, crediting, referrals
- **Files:** `main.py` `_mint_signup_coins`, `_credit_wallet_from_vault`,
  `_apply_referral`, `_settle_referrals`.
- **Change:** mint under `_lock_vault`. Credit: wallet first, then lock, then
  refresh wallet and referral, then pay and mark rewarded in one commit.
  Callers stop setting `rewarded` themselves.
- **Verify:** Task 1 referral/mint/credit tests pass.

### Task 4 — `_sync_coins`
- **Change:** a fast path that returns without writing when
  `paid == level and bool(awaiting) == False`. Otherwise lock, refresh the
  wallet, re-verify, recompute, and refund via `_deposit_into(v, …)`; one
  commit.
- **Verify:** the sync tests pass.

### Task 5 — deletion lifecycle
- **Change:** `_soft_delete_account` does wallet → vault in a single locked
  commit. `_restore_account` locks, refreshes `rec`, and returns if it is
  already restored. The `_reactivate_on_signin` recycle path does its wallet
  write under the lock.
- **Verify:** the restore test passes; `test_auth_hardening.py` and
  `test_retention.py` still pass.

### Task 6 — backfill
- **Change:** move the "mint for wallet-less Active users" loop inside the
  `if not migrated or migrated.value != "vault":` block.
- **Verify:** the backfill test passes; `test_schema_migrations.py` and
  `test_schema_lock.py` pass.

### Task 7 — full verification
- Full CI list on SQLite, the Postgres-gated suite on :54329, and a
  before/after run of the Postgres tests against `86dc79e`'s main.py.
