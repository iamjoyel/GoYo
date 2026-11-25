# Deleted-account identity check — plan

The brief from the starting session fixed the design and the done-criteria, so
phases 1 and 3 were taken as approved by it; phase 4 ran in this session (no
per-task subagents: one file, tightly coupled edits), with `/code-review high`
as the independent review.

## Baseline (phase 2)

`fix/deletion-identity` from origin/main fe6fb1f. Full `ci-backend.yml` list,
SQLite, R2/Resend blanked: **2370 passed, 21 skipped, 2 failed** — the two
known local `test_r2_client.py` failures (botocore 1.35):
`test_config_checksums_only_when_required`, `test_put_object_is_a_plain_put_with_no_crc_trailer`.

Postgres-only tests ran locally against a scratch `pgserver` cluster
(`GOYO_TEST_POSTGRES_URL=postgresql://postgres@localhost:55439/goyo_test`).

### Task 1 — red tests
- **Files:** `backend/test_deletion_identity.py` (new)
- **Verify:** `pytest test_deletion_identity.py` → 20 failed, 8 passed on
  unchanged code (the 8 are guards that must keep passing: a new holder signs
  in, the sweep never erases a new holder, a bound record restores beside an
  erased one, the Postgres erase-only-the-bound-account race).

### Task 2 — `_deletion_hold` + `_deletion_record_for_account` + `_held_for_review`
- **Files:** `backend/main.py` (replaces `_erase_held`, ~9472)

### Task 3 — `_lock_deletion_record(db, rec_id, account_id=None)`
- **Files:** `backend/main.py` (~9583): filter `user_id == account_id` when given.

### Task 4 — shared operations enforce identity
- `_erase_deleted_account(db, rec, account_id, via) -> Optional[dict]`: hold →
  commit, audit `account_purge_held`, None. Wallet fallback removed.
- `_restore_account(db, user, rec)`: lock by `(rec.id, user.id)`; hold → False,
  audit `account_restore_held`.
- `purge_personal_data`: no account lookup by address; `user_id=None` with a
  holder raises.

### Task 5 — callers
- `_reactivate_on_signin`: record by account id, user re-read by id, stray
  open record for the address → held 403; erase None → held 403.
- `_expire_ledger`, `run_deletion_maintenance`: `_deletion_hold(rec, rec.user_id)`,
  lock by account, count an erase only when it ran.

### Task 6 — direct `purge_personal_data(db, email)` callers in older tests
- Pass the account id where an account holds the address.

### Task 7 — CI registration + prod check
- `.github/workflows/ci-backend.yml`: add `test_deletion_identity.py` after
  `test_deletion_ledger_expiry.py`.
- `.claude/workflow/deletion-identity/prod-check.md`: read-only counts.

**Verify (all):** full CI list with Postgres → only the 2 known R2 failures.
