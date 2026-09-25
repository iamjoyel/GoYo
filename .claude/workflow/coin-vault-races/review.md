# Coin vault races — review

## Production audit (read-only, 2026-09-25, before the fix)
The audit ran as standalone SQL in a `READ ONLY` transaction inside the
backend container. It did not import `main` (importing runs the boot
backfill) and printed aggregates only.
- **Seals:** one vault row (id=2), and its seal verifies; 14 wallets, 0
  broken seals, 0 awaiting.
- **Conservation:** `total_minted` 1500 = vault 1480 + wallets 20, drift 0.
- **Accounts:** 14 non-admin users, all Active, 0 deletions, and 0 Active
  users without a wallet. 1 referral, rewarded.
- **Anomaly:** 15 mints for 14 accounts. Most likely the boot backfill minted
  one signup a second time; all 100 coins of that mint are still in the vault.
  **Not corrected:** that would need a re-seal of the vault, which is a
  decision for the owner.

## Stage A — fresh reviewer subagent, against design.md + plan.md
Every plan item is done, with no reformatting or scope creep. Its findings:

| Finding | Outcome |
|---|---|
| `_get_coin_row` rollback discards caller state (not in the design's scope list) | Kept; every current caller has nothing pending. The docstring now states the rule. |
| `_vault_deposit` left with no callers | Removed. |
| Double-tapped delete re-files an empty wallet | Fixed (see B-1). |
| Postgres tests skip in CI, so CI never exercises the locks | Fixed: `ci-backend.yml` gains a `postgres:16` service and `GOYO_TEST_POSTGRES_URL`. |
| `_race` never checked for hung threads | Fixed: it now asserts no thread is alive. |
| One-time migration writes the vault without `_lock_vault` | Accepted: it runs once, on a fresh database, under the boot schema lock. |

## `/code-review high` on `0d3dc62`

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| B-1 | Major | `_soft_delete_account` doesn't re-check `user.status` under the lock. A double-tapped delete filed `[50, 0, 0, 0, 0, 0]` ledger records, and a restore reads the newest, so the user got 0 coins back. | **Fixed**: a red test (`test_a_double_tapped_delete_records_the_wallet_once`) first, then a status re-check under the lock. |
| B-2 | Minor | `_vault_deposit` is dead code, and a trap because it commits. | **Fixed**: removed. |
| B-3 | Minor | The `_get_coin_row` rollback is a trap for future callers. | **Fixed**: the docstring requires nothing pending. |
| B-4 | Minor | `_lock_vault` orders by id; `_get_vault` didn't. | **Fixed**: `_get_vault` orders by id too. |
| B-5 | Minor | Wallets awaiting payment took the lock and re-sealed on every `/progress`. | **Fixed**: nothing is written when nothing is affordable and the wallet is already pending. |

## Verification
- Red first: all 8 new tests failed on `86dc79e`.
  - 800 of 4000 concurrent mints lost.
  - Concurrent credits to one wallet left the vault at 975 instead of 800.
  - Settling one referral from 6 threads left 1020 coins in vault+wallets
    against 1000 minted (it was paid twice).
  - Two restores took 50 coins from the vault twice.
  - A `UniqueViolation` when a new user's wallet was created twice.
  - The boot backfill re-minted a signup (6800 vs 6700).
  - The two remaining SQLite tests failed as designed: the `referral=`
    argument didn't exist, and a settled wallet was re-sealed.

  The double-delete test, added after review, was also red first.
- After: `test_coin_races.py` passes 9 of 9 against local Postgres 16, stable
  over repeated runs.
- The full CI list with `GOYO_TEST_POSTGRES_URL` set (mirroring the new CI):
  **729 passed, 0 skipped**. Without it, the two lock test files give 8
  passed, 7 skipped.
- Boot races re-run on the new code: seeding with 30 wallet-less users, 0 of
  12 workers died and every round minted exactly 3000. Empty-database table
  race: 0 of 8 died.

## Data correction (2026-09-25, after deploying `b0df20f`, at the owner's request)

**Evidence** (read-only, from inside the container; emails never printed):
- **Current accounts:** each of the 14 has exactly one audited
  `signup_completed` event, and none has a deletion record. They account for
  1400 coins.
- **The purged test account:** user ids 2 and 3 are gone, but only one purge
  was audited, as `test_account_purged` on 2026-08-03. Its detail reads
  "soft-deleted + reversed 100-coin signup mint".
- **Cause undetermined:** the extra 100 is either a boot-backfill double mint
  or a second test account whose mint was never reversed. Either way, no
  living account is behind it.
- **Last write:** the vault was last written on 2026-09-24 at 21:43:08, the
  last signup's mint.

**Correction:** one transaction that:
1. takes `SELECT … FOR UPDATE` on the vault (the app's coin lock);
2. aborts unless the values are still 1480/1500, the seal verifies, and
   conservation holds;
3. sets coins 1480 → 1380 and `total_minted` 1500 → 1400;
4. re-seals with the app's formula and verifies the new seal before commit;
5. writes an audit row `vault_mint_corrected` (severity warning) with the old
   values and how to undo it.

The script printed `vault 2: coins 1480->1380, total_minted 1500->1400,
wallets 20; committing` and then `committed`.

**Still to do:** the independent read-only re-audit after the commit was
blocked by the session's permission classifier. It should show 1400 ==
1380 + 20, `seal_ok=True`, and 14 implied mints.
