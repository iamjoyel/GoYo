# Deleted-account identity check — review

`/code-review high` on `main...fix/deletion-identity` (85f37cc + 65f48ef).
No critical or major findings.

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 1 | Nit (design) | `main.py` `_deletion_hold` rival check: an old holder's held, unpurged record at an address also holds a later holder's own bound record — no restore, and no 30-day erase (retired at year 5). | **Kept, for the owner to confirm.** It is the strict reading of the brief ("ambiguous = more than one open record, or an address reused by a later account"). Production count: `prod-check.md` query 1 `held_ambiguous`. |
| 2 | Pre-existing (spec) | `_expire_ledger` still retires a held record at year 5 (coin figures zeroed). The brief says "do not mutate ledger state for held records". | **Kept, for the owner to confirm.** Past five years nothing can be restored or erased through it, and Privacy Policy §9 needs the ledger gone; the row stays as the cleanup still owed (#102). One-line change to skip it if the owner prefers. |
| 3 | Nit | The sign-in stray-record lookup was case-sensitive; the rival check and the production queries compare lower-cased addresses. | **Fixed:** `func.lower(DeletedAccount.email)`. |
| 4 | Nit (copy) | The 403 said "before it can be restored" even past the deadline, when PR #94 says only an erase is possible. | **Fixed:** "needs a review by our team before you can use this address again". |
| 5 | Nit | A hold that appears in a race between the check in `_reactivate_on_signin` and the one in `_restore_account` writes two audit rows. | Skipped: harmless, race only. |
| 6 | Nit (tests) | `test_deletion_identity.py` `_coins` takes a snapshot of the whole shared SQLite database; a maintenance-thread run already in flight could change it. | Skipped: the thread is idled for this file; it passed in both local full-list runs. |

## Second round: evidence-based binding (`ac56e77..655146c`)

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 7 | Nit | The old rule's same-day bindings were not flagged, though the new rule holds same-day records as unproven. | **Fixed:** flagged as `bound_but_unproven_same_day` and held. |
| 8 | Pre-existing (design) | `account_cutover_status.deletions_bound` counts held (unbound) records, so renames stay off until the owner resolves them. | Kept, for the owner to confirm. |
| 9 | Nit (tests) | The `address_events` evidence path was untested. | **Fixed:** new test. |
| 10 | Nit | A record bound to an Active account writes an `account_purge_held` row on every daily sweep. | Skipped: it is an anomaly worth seeing. |
| 11 | Nit | Held records are visible only through SQL; there is no admin view. | Follow-up. |

Full list before the round-two fixes: 2428 passed, 3 failed (the two R2 ones, plus a `test_connect_websocket` timing flake that passed 8/8 when re-run alone).

Final verification for round one (full `ci-backend.yml` list + `test_deletion_identity.py`, SQLite, local Postgres 16 for the race tests): **2419 passed, 2 failed** — the same two `test_r2_client.py` failures as the baseline (2370 passed, 21 skipped, 2 failed).
