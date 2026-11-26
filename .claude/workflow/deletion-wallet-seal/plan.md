# Deletion verifies the wallet seal: plan

Baseline: the CI backend list at 4b42b91 (see "Baseline" below).

### Task 1: Tests first (red)
- **Files:** `backend/test_deletion_settlement.py` (new).
- **Change:** add these tests:
  1. A valid deletion moves the wallet into the vault, and the ledger balances.
  2. A valid restoration pays it back exactly once.
  3. A broken wallet seal: the account is Deleted and its token revoked, no coin moves, the
     wallet row is byte-for-byte unchanged, the record holds 0 restorable coins plus the held
     figures and reason, and the critical audit event is written.
  4. A restore of a held record: the account is Active, the wallet is not resealed, and the
     vault is unchanged.
  5. The 30-day erasure of a held record: the data is erased, and no coin enters the vault.
  6. A broken vault seal at deletion is held the same way, and the wallet keeps its verified
     coins.
  7. A wallet tampered with after a valid deletion is not resealed by restore; the record is
     held instead.
  8. A deletion that fails before its commit leaves nothing behind, and the retry settles
     exactly once.
  9. A double delete and a double restore are no-ops.
- **Verify:** `pytest test_deletion_settlement.py` fails on 3, 4, 5, 6 and 7 against unchanged
  main.py.
- **Done when:** the red run is saved to `red-run.txt`.

### Task 2: Columns
- **Files:** `backend/main.py`: the `DeletedAccount` model, and `_ADD_COLUMNS` (after
  `held_reason`).
- **Change:** add `settlement_held_reason` (String), `held_coins` (Integer) and
  `held_paid_levels` (Integer), all nullable.
- **Verify:** `python -m py_compile main.py`.

### Task 3: `_soft_delete_account`
- **Change:** after the refresh under the lock, set `held` to the first that applies:
  - "wallet seal did not verify" if `not _coin_row_verified(row)`;
  - otherwise "vault seal did not verify" if `not _vault_verified(v)`.

  If `held` is set:
  - don't touch the wallet;
  - record 0/0 plus the held figures and reason;
  - skip `_deposit_into`;
  - audit `account_settlement_held` as critical after the commit.

### Task 4: `_restore_account`
- **Change:**
  - If the record has a held settlement: restore the status, leave the wallet and vault alone.
  - Otherwise, if the wallet or vault seal fails: restore the status, hold the settlement on the
    record, and audit.
  - Otherwise: as now.

### Task 5: `_erase_deleted_account` and `_expire_ledger`
- **Change:**
  - In the erase, a held record makes no deposit. Copy the wallet's last figures into
    `held_coins` and `held_paid_levels` before the purge.
  - In the ledger-retire branch, also zero `held_coins` and `held_paid_levels`.

### Task 6: CI list
- **Files:** `.github/workflows/ci-backend.yml`.
- **Change:** add `test_deletion_settlement.py` after `test_deletion_identity.py`.

### Task 7: Full suite and review
- **Verify:**
  - `py_compile`;
  - the full CI list (compare it with the baseline);
  - `/code-review high`, with the outcome in `review.md`.

## Baseline (4b42b91, before any change)

The CI backend file list, with the CI env and `GOYO_R2_*` / `GOYO_RESEND_API_KEY` blanked:

- **Result:** 2452 passed, 27 skipped, 2 failed.
- **The two failures:** in `test_r2_client.py`, `test_config_checksums_only_when_required` and
  `test_put_object_is_a_plain_put_with_no_crc_trailer`.
- **Why they don't count:** they are pre-existing and local-only. This machine has botocore
  1.35, and CI's pinned stack passes them.

## Deviation

Tasks 2–6 were done inline, not by a subagent per task. The whole change is about 100 lines in
four functions of one file, all under the same lock rule, so splitting it would have cost more
context than it saved.
