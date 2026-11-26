# Code review: address-event-retention

Reviewed inline at high effort on the branch diff. No findings to fix.

| Checked | Result |
|---|---|
| Every reader of `address_events` | `_address_blockers` (120 s), `signup_complete` (30-minute ticket) and `_guard_address_writes` (session start, plus released-and-unheld). A recent event still protects each after a sweep; there is a test per reader. |
| `backfill_account_ownership` acquisitions | Sign-up and rename both set `users.email_since` in the same transaction as the acquired event, so `ownership_start` takes the same moment from `email_since` once the event is gone (under a second apart). `_suspect_binding` and `deletion_decision` only look at the current holder of the record's address. |
| Released-and-unheld after 30 days | Documented on the model. The guard covers exactly the MOVED and OWNED columns `_address_blockers` checks, so an orphan write blocks the next taking rather than reaching a new holder. |
| `_expire_epoch` | Exact SQL cutoff, oldest first, bounded, and the delete re-checks. A NULL `at` is kept. |
| Index | `ix_address_events_at` matches SQLAlchemy's own name for `index=True`, so `CREATE INDEX IF NOT EXISTS` is a no-op where it already exists. |
| Test isolation | Run out of CI order (`test_retention`, `test_account_ownership`, `test_deletion_identity`), `test_deletion_identity::test_the_sweep_holds_an_unbound_record_past_its_deadline` fails on main too. It's a pre-existing order dependence and passes in CI order. |

Plan note: two files plus tests, done inline.
