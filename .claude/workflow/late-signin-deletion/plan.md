# Late sign-in after the deletion deadline — plan (as built)

## Departures from the workflow

The brief came from the session that started this one and was already fully
specified, so its "what done looks like" stood in for both gates (the design
gate and the plan gate). The change is one tightly coupled cluster in
`main.py`, so it was built in this session rather than one subagent per task.
`/code-review high` is the review stage.

## Baseline

Taken on 2026-11-20 at a9140c1, using the CI file list and the CI env, with
R2 and Resend blanked: **2074 passed, 10 skipped, 2 failed.** The two failures
are known and local-only:

- `test_r2_client.py::test_config_checksums_only_when_required`
- `test_r2_client.py::test_put_object_is_a_plain_put_with_no_crc_trailer`

The Postgres tests ran against a throwaway local Postgres built from the
pgserver wheel, on port 55432.

## Tasks

### Task 1: failing tests
- **Files:** `backend/test_deletion_deadline.py`
- **Change:**
  - hermetic tests for ±1 s around the deadline (Google and Apple), late
    password sign-in, the sweep after a late sign-in, the sweep at the deadline,
    and direct restore refused;
  - a failed erase answering 503;
  - passkey and refresh, and the profile route;
  - a fresh signup carrying only the ledger, and the backfill;
  - wallet coins returned on erase;
  - three Postgres races: late sign-ins vs the sweep, in-window sign-ins vs the
    sweep, and a sign-in during the sweep's erase.
- **Done when:** red for behavioural reasons (old account handed back, 200 not
  401/404/503), not for import errors.

### Task 2: plumbing
- **Files:** `backend/main.py`
- **Change:**
  - add `DeletedAccount.restore_until`, with an `_ADDITIVE_COLUMNS` entry;
  - add `_utcnow`, `_deadline_from_deleted_at`, `_restore_deadline`,
    `_restorable` and `backfill_restore_deadlines()`, run under the schema lock
    next to `backfill_coin_economy()`;
  - have `_soft_delete_account` write `restore_until`.

### Task 3: one lock, one decision
- **Change:**
  - add `_lock_deletion_record` (`FOR UPDATE` + `populate_existing`);
  - add `_erase_deleted_account`, which sets `purged_at`, clears `user_name`,
    returns any wallet coins to the vault and purges, all in one commit;
  - `_restore_account` now locks the record and refuses when the record is not
    `_restorable`;
  - rewrite `_reactivate_on_signin` to return active, restored or erased;
  - the sweep re-checks under the lock.

### Task 4: callers
- **Change:**
  - `_find_oauth_user` returns None on erased, so Google and Apple answer
    `signup_required`;
  - `/api/auth/login` answers 401;
  - `/signup/complete` falls through to signup;
  - `GET /api/app/user/{email}` answers 404;
  - `/api/auth/refresh` refuses Deleted.

### Task 5: CI and verification
- **Change:** register the file in `.github/workflows/ci-backend.yml`, then run
  the full list.
- **Mutation check:**
  - **Lock removed:** all three Postgres race tests go red. Restoring the lock
    makes them green again.
  - **Wallet:** the wallet test is red without the fix.
