# Deletion verifies the wallet seal before settling coins: design

## Problem

`_soft_delete_account` (backend/main.py) moves the wallet's balance into the global vault and
records it in `deleted_accounts`. It never checks the wallet's seal. The 30-day erasure
(`_erase_deleted_account`) does check it. So a wallet edited directly in the database (broken
seal) could:

- raise the vault balance by whatever the edited row said; and
- have the edited figure recorded in `coins_at_deletion` / `paid_levels_at_deletion`.

A restore inside the window then paid that recorded amount back out under a fresh, valid seal.
In other words, deleting and restoring laundered a tampered balance into a genuine one.

There's a second problem with the same shape: the vault itself. `_deposit_into` quietly does
nothing when the vault seal is broken. Meanwhile the wallet was still emptied and the full
amount recorded, so the coins left both the wallet and the vault.

## Approach

Settle the coins only when both seals verify. The checks run after the vault lock is taken and
the wallet row is re-read under it, which is the coin-lock rule.

**When either seal fails, the settlement is held:**
- The deletion itself goes ahead as usual: status `Deleted`, the token version bumped (access
  revoked), and a ledger record with `restore_until` and `ledger_expires_at`. The 30-day erasure
  runs on schedule.
- No coins move. The wallet row is left exactly as it is, as evidence (the same rule as
  `_sync_coins` and `reseal_wallets`: never reseal a tampered wallet). The vault is not touched.
- `coins_at_deletion` and `paid_levels_at_deletion` are 0. Only verified amounts are ever
  restorable.
- New columns on `deleted_accounts`:
  - `settlement_held_reason`: why the coins were not settled.
  - `held_coins` and `held_paid_levels`: the wallet's figures as read, unverified, for whoever
    reconciles.
- A critical `account_settlement_held` audit event is written.

**Restore of a held record:** the account comes back, but the wallet is not written and the
vault is not drawn from. The wallet stays as it was: frozen as tampered, or still holding its
own verified coins when it was the vault that failed.

**Restore of a normal record whose wallet seal fails by then** (edited after the deletion): the
same rule applies. Don't overwrite a broken seal with a fresh one. Hold the settlement on the
record with a reason, and leave the recorded coins in the vault.

**Erasure:** decided afresh under the lock.
- Coins whose seals both verify now are deposited, even on a record held at deletion (a vault
  mended since). This writes an `account_settlement_released` audit event; the reason stays as
  history.
- A failing wallet seal is held whatever the balance, because `paid_levels` is sealed too.
- Coins the vault can't take are held.
- On a hold, just before the purge removes the wallet row, its last figures go to `held_coins`
  and `held_paid_levels`.

**`_fulfil_pending`:** skips Deleted accounts. A held deletion leaves `awaiting_coins` as it
was, and a later mint must not pay a deleted wallet.

**Ledger retirement:** clears `held_coins` and `held_paid_levels` along with the other coin
figures. The reason stays.

**Idempotent:**
- Every path is one commit under the vault lock. A failure rolls everything back, and a retry
  starts from scratch.
- A repeated delete returns early on `status == "Deleted"`, as it does now.
- A repeated restore finds `restored` already set.
- A repeated erase finds `purged_at` already set.

Rejected:
- *Use `held_reason`.* It also blocks restore and erasure, and the task says personal-data
  deletion must go on.
- *Refuse the deletion when the seal fails.* A traveller's right to delete must not depend on a
  coin seal.
- *Zero the tampered wallet.* That destroys the evidence and reseals a row nobody can vouch for.

## Scope

**In:**
- `_soft_delete_account`, `_restore_account`, `_erase_deleted_account`, and the ledger-retire
  branch of `_expire_ledger`.
- Three columns: model plus `_ADD_COLUMNS`.
- Tests.

**Out:**
- An admin screen or endpoint for reconciling held settlements. The record and audit event are
  the hand-off.
- Changing how tampered wallets are shown elsewhere.

## Touched surfaces

- **backend only:** `backend/main.py` and the new `backend/test_deletion_settlement.py`
  (added to `ci-backend.yml`).

## Data & API changes

- `deleted_accounts.settlement_held_reason VARCHAR NULL`
- `deleted_accounts.held_coins INTEGER NULL`
- `deleted_accounts.held_paid_levels INTEGER NULL`

All three are added at startup by the existing `_ADD_COLUMNS` list, since there is no Alembic.
No endpoint shapes change.

## Risks & unknowns

- **A held account restored inside the window gets no coins back.** This is intended, and the
  reconciler decides.
- **Production:** once this is deployed, any wallet already tampered with whose owner deletes
  will show up as a held record rather than a vault credit. How many exist on production is
  unknown.
- **Re-signup at the same address:** it still mints nothing (the ledger row exists), the same as
  today.
