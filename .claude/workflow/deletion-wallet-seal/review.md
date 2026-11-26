# Code review: deletion-wallet-seal

`/code-review high`, run on the uncommitted branch diff before the first commit. It returned 4
findings: none Critical, 2 Major, 2 Minor. All four are fixed, and the tests for findings 1 and 2
were shown red against the old lines (see `red-run.txt`).

| # | Severity | Where | Finding | Outcome |
|---|---|---|---|---|
| 1 | Major | `main.py` `_fulfil_pending` | A deletion held because the vault seal failed keeps `awaiting_coins` set, since the wallet isn't written. Once the vault was mended, the next mint paid that Deleted account's levels, and the erasure couldn't settle them. | **Fixed:** `_fulfil_pending` skips `User.status == "Deleted"`. Test: `test_a_mint_never_pays_a_deleted_wallet_held_with_a_payout_pending`. |
| 2 | Major | `main.py` `_erase_deleted_account` | The erase trusted the deletion-time hold. A record held only for the vault dropped its verified wallet coins with the purge, even after both seals verified again, so `vault_balanced` would read false for good. | **Fixed:** the erase decides afresh under the lock. When both seals verify, it deposits and writes an `account_settlement_released` audit event; the reason stays as history. Test: `test_a_vault_held_wallet_is_settled_at_erasure_once_both_seals_verify`. |
| 3 | Minor | same | The erase held only when the wallet had coins, so an emptied wallet with edited `paid_levels` was purged with no record. | **Fixed:** a failing wallet seal is held whatever the balance. Test: `test_a_wallet_tampered_after_deletion_is_held_at_erasure`. |
| 4 | Minor | tests | Two paths had no test: the erase-time hold, and a vault that fails at restore. | **Fixed:** the test above, plus `test_a_vault_broken_at_restore_holds_and_reseals_nothing`. |

No CLAUDE.md governs this code; none exists in the repository.
