# Late sign-in after the deletion deadline — review

I ran `/code-review high` on the working diff. It reported 10 findings and
none was Critical.

## Fixed

1. **The startup backfill could stop boot.**
   - `_deadline_from_deleted_at` now also catches `OverflowError` and `OSError`
     from `astimezone()`. A year-one date would otherwise have hit them.
   - The startup call is wrapped, so a failure prints and does not take the
     API down.
   - The test now covers a year-one row.
2. **Vault creation could drop the record lock.** On an empty vault table,
   `_lock_vault` → `_get_vault` commits, and that commit released the record
   lock halfway through a restore or erase. `_lock_deletion_record` now calls
   `_get_vault` before taking the lock.
3. **Two new branches had no tests.** Added tests for:
   - the 403 when a Deleted user has no open record;
   - the `signup_complete` path where the account is erased and the request
     falls through.

## Not changed (deliberate)

- **The 403 for a Deleted user with no open record.** Neither reopening nor
  erasing the account on a guess is safe. Query 2 in `prod-check.md` counts any
  such rows.
- **`signup_complete` burns the mailed code when it erases.** The erase takes
  the code with it, so that request gets an ordinary 401 and a resend works.
  Reaching this path needs the deadline to pass within one 30-minute ticket.

## Skipped (follow-ups for the owner)

- **Admin undelete.** `PUT /api/admin/users/{id}/status` can set a Deleted
  account Active. That bypasses the deadline, and the sweep later erases the
  now-live account.
- **The paid-levels mark.** A fresh account after an erase, like one after the
  old sweep, has old levels paid again. `_sync_coins`' void branch also lowers
  any carried mark. This is a coin-economics decision.
- **Credits into Deleted wallets.** Referral settlement still pays a Deleted
  referrer. The erase now returns those coins to the vault, but a credit racing
  the purge can still 500 the referee's signup. The root fix is to stop credits
  at the source.
- **The erase holds the vault lock through the purge's R2 deletes.** This is
  documented in the code. The fix would be a two-step erase.
- **`_deadline_from_deleted_at` and `_days_since` parse `deleted_at`
  separately.**
