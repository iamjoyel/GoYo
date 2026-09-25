# Coin vault races — design

## Problem
The coin ledger is a single sealed `global_vault` row plus a sealed `user_coins`
row per wallet. Every change reads those rows, does the arithmetic in Python,
re-seals and writes them back, with no lock. Production runs two uvicorn
workers on one Postgres, so two requests can interleave:

- **Lost mint:** two signups on different workers both read `coins=1000`, both
  write `1100`, and 100 minted coins vanish. The re-seal is computed from the
  written value, so the tamper check stays green.
- **Double payout / conservation breaks:** two `/progress` calls for one user
  can both pay the same level. A referral credit racing a `/progress` rewrite,
  or an account deletion, overwrites the other's wallet value. Coins then
  appear or disappear.
- **Double referral reward:** two workers settling pending referrals both see
  `rewarded=False` and both pay.
- **Double restore:** two concurrent sign-ins inside the restore window both
  withdraw the wallet from the vault.
- **Double mint at boot:** `backfill_coin_economy()` mints 100 for every
  Active user without a wallet row, but signup mints without creating one. So
  anyone who signs up and never loads Explore before the next deploy is minted
  twice.

## Approach
**The vault row is the coin lock.** A new `_lock_vault(db)` does
`SELECT … FROM global_vault … FOR UPDATE` (with `populate_existing`, so it
never computes on a stale identity-map copy). Every coin mutation follows one
shape:

1. Make sure any wallet row exists (`_get_coin_row`; this may commit).
2. `v = _lock_vault(db)`.
3. `db.refresh(wallet)` to re-read the wallet under the lock.
4. Mutate.
5. One commit, which releases the lock.

Nothing commits between 2 and 5.

- One global mutex rather than per-row locks. Every coin path touches the
  vault anyway, and a single lock order means no deadlocks. Coin writes are
  rare and take milliseconds, so serialising them costs nothing at this scale.
- `_sync_coins` gets a lock-free fast path. When the wallet is already settled
  (paid == level, awaiting flag correct), it returns without writing. Today it
  re-seals on every `/progress` call, which is itself a stale write racing
  other updates.
- `_vault_deposit` splits into `_deposit_into(v, amount)` (on an
  already-locked vault) and the committing wrapper, so `_sync_coins` and
  `_soft_delete_account` can refund inside their own transaction.
- `_credit_wallet_from_vault(..., referral=None)` marks the referral rewarded
  in the same commit as the payment, and pays nothing if it finds the referral
  already rewarded under the lock.
- `_restore_account` re-checks `rec.restored` under the lock.
  `_soft_delete_account` does wallet → vault in one commit; today a crash
  between its two commits loses the coins.
- **Backfill:** the "mint for every wallet-less user" loop moves inside the
  one-time `coin_model` migration block, where it belongs. Production has the
  flag set, so it never runs again. Every real account is created by signup,
  which mints.

Rejected: per-row `FOR UPDATE` on wallet and vault. It needs a strict lock
order across seven call paths for no throughput benefit here.
Rejected: atomic `UPDATE … SET coins = coins + n`. The HMAC seal is computed
in Python over the new value, so the read and the seal must sit under one lock.

## Scope
In: `_mint_signup_coins`, `_vault_deposit`, `_sync_coins`,
`_credit_wallet_from_vault`, `_apply_referral`, `_settle_referrals`,
`_soft_delete_account`, `_restore_account`, `_reactivate_on_signin`, and the
backfill mint loop.
Out: correcting any coins already mis-minted in production (a read-only audit
is offered separately); SQLite locking (dev only, where `FOR UPDATE` is a
no-op).

## Touched surfaces
backend only: `backend/main.py`, a new `backend/test_coin_races.py` and the CI
list.

## Data & API changes
None. No schema, endpoint or response change.

## Risks & unknowns
- Every coin write now waits on one row lock. A long transaction holding it
  would stall coin writes, but no path does network I/O under it.
- Callers that already have unflushed changes in the session carry them into
  the locked transaction. That is harmless (autoflush is off), but each caller
  is reviewed.
