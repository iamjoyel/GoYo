# Late sign-in after the deletion deadline — design

## Problem

A deleted account can be restored by signing in within 30 days. After that, the
Privacy Policy (§9 Data Retention, `legalContent.js` line 117) and the
delete-account page say the personal data "is permanently erased" and "we cannot
recover it for you afterwards". The App Store reviewers were told the same thing.

`_reactivate_on_signin` broke that promise. Past the window it did not refuse.
It took the "recycled" branch: `status = "Active"`, `rec.restored = True`, and it
handed the traveller back the **old** user row, with its profile, Connect chats,
trips, photos, ratings and sign-in history. `run_deletion_maintenance` skips
restored records (`if rec.restored: continue`), so that data was never erased.
The only thing standing between a late sign-in and full resurrection was the
daily sweep happening to run first.

Second, smaller gap: nothing serialised sign-in against the sweep. A sign-in
could read the record, the sweep could purge, and the sign-in could then mark
the purged record restored.

## Approach

1. **Explicit deadline.** `deleted_accounts.restore_until` holds an ISO-8601
   UTC timestamp with an explicit `+00:00`. It is written at deletion, and
   backfilled at startup for existing rows from `deleted_at + 30 days`.
   `deleted_at` is naive server-local time, which is UTC in the container
   (compose sets no TZ). The backfill runs under the schema lock. A row whose
   deadline cannot be computed counts as past it.
   - `_restorable(rec)` is true only when the record is not restored, not
     purged, and `now <= restore_until`.
   - `_restore_account` checks it itself, under the lock, so no caller can
     restore a late record.
2. **One lock, one decision.** Sign-in and the sweep both take
   `SELECT … FOR UPDATE` on the `deleted_accounts` row before deciding, and both
   re-read the user row under it. Lock order is record, then vault, then wallet,
   and nobody who holds the vault ever waits for a record, so there is no cycle.
   `_get_coin_row` (which may commit) runs before the lock.
3. **Late sign-in erases.** Past the deadline, sign-in runs the same
   `_erase_deleted_account` the sweep runs, inline and under the lock, and
   reports `"erased"`.
   - Google and Apple then get `signup_required` and a ticket, so the traveller
     signs up fresh.
   - Password login gets 401.
   - `/signup/complete` falls through to a normal signup.
   - Profile load gets 404.
   - If the erase fails, the change rolls back, the account stays Deleted and
     unreachable, and sign-in answers 503 honestly: "try again in a few
     minutes".
4. **What carries over.** Only what §9 lists: the ledger row, holding the email
   and the coin figures for 5 years. Through `_deletion_record`, that row stops
   a second signup mint and a referral payout. The erase also clears the
   ledger's `user_name`, which §9 does not list. The coins the account had went
   to the vault at deletion and stay there. `total_minted == vault + wallets`
   holds.
5. **Refresh / passkey.** Deleting the account bumps `token_version`, so every
   token and passkey is already dead. The refresh route now also refuses a
   `Deleted` row outright, as defence in depth: it never revives anything.

Rejected:
- **Refuse late sign-in and wait for the sweep.** The traveller is stuck for up
  to a day, and signup is blocked while the old row exists.
- **An advisory lock keyed by email.** The record row already exists to lock,
  and the owner asked for `FOR UPDATE`.
- **Seeding the fresh wallet's `paid_levels` from the ledger,** which the old
  "recycled" branch did. `_sync_coins`' void branch lowers `paid_levels` to the
  current level on the first progress call, so the seed would be cosmetic.
  That is a coin-economics question for the owner (see Risks).

## Scope

- **In scope:**
  - the `deleted_accounts` model and migration, plus the backfill;
  - `_soft_delete_account`, `_restore_account`, `_reactivate_on_signin`,
    `run_deletion_maintenance`, and a new `_erase_deleted_account`;
  - the sign-in callers: `_find_oauth_user`, `/api/auth/login`,
    `/signup/complete` and `GET /api/app/user/{email}`;
  - the Deleted refusal in `/api/auth/refresh`;
  - a new `test_deletion_deadline.py`.
- **Out of scope:**
  - legal text (it already says the right thing; no change without the owner's
    yes);
  - the app, which already treats `signup_required` as the new-traveller path;
  - the admin email-change flow (another session);
  - admin "set status Active" on a Deleted account (follow-up);
  - `_sync_coins` paid-levels semantics (follow-up).

## Touched surfaces

- backend only: `backend/main.py`, `backend/test_deletion_deadline.py`
- `.github/workflows/ci-backend.yml`, which registers the new test file

## Data & API changes

- **New column:** `deleted_accounts.restore_until VARCHAR`, nullable and
  additive, added through `_ADDITIVE_COLUMNS` on both backends and backfilled
  by `backfill_restore_deadlines()`.
- **`_reactivate_on_signin`** returns `"active" | "restored" | "erased"`.
  `"recycled"` is gone.
- **Response changes:**
  - **Google/Apple:** `status: "signup_required"` instead of `"ok"` with the old
    account.
  - **`/api/auth/login`:** 401 instead of 200.
  - **`GET /api/app/user/{email}`:** 404 instead of the old profile.
  - **`/api/auth/refresh`:** 401 for a Deleted row. It was already 401 by
    version.

## Risks & unknowns

- **The inline erase does R2 deletes under the row lock.** A sign-in that races
  the sweep waits for it, which is the intended "waits".
- **`deleted_at` is naive.** The backfill reads it as server-local time, and in
  production the server clock is UTC.
- **Already-restored late records can't be detected from the ledger alone.**
  There was no `restored_at`. See `prod-check.md` for the heuristic query, built
  on `login_events` and `audit_logs`.
- **Admin undelete.** `PUT /api/admin/users/{id}/status` can set a Deleted
  account Active without touching the record. The sweep then erases an Active
  account at the deadline. This is a pre-existing follow-up.
- **The paid-levels mark never actually held** after a recycle or a fresh
  signup, because `_sync_coins` lowers it. This is a pre-existing follow-up.
