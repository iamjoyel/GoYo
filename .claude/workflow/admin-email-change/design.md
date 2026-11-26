# Admin login-email change — design

## Problem

`PUT /api/admin/login-email` (main.py ~3737) switched where an admin's sign-in
codes go the moment any code-signed dashboard session asked, and handed back a
fresh token for the new address. Nothing proved the caller held the current
mailbox or the new one. So anyone holding an admin session for a few minutes (an
unlocked laptop, a token lifted from localStorage) could move the login to a
mailbox they control and keep admin access long after the stolen 12-hour session
ended. The owner's own login would then simply stop receiving codes.

## Approach

A three-step change, each step needing a mailbox, none of them a session alone:

1. **Start** — `POST /api/admin/login-email/start {new_email}`. Validates the
   address, refuses one already in use, and mails a single-use 6-digit code to
   the **current** address. The mail names the requested new address, so an
   owner who did not ask sees what is being attempted.
2. **Prove the current mailbox** — `POST /api/admin/login-email/verify-current
   {new_email, code}`. On a right code, mails a second, separate code to the
   **new** address.
3. **Prove the new mailbox** — `POST /api/admin/login-email/confirm
   {new_email, code}`. On a right code, in one transaction: switch
   `users.email`, bump `token_version` (every session of the account dies,
   this tab's included), delete every outstanding `login_codes` row for both
   addresses and the pending change itself. Then mail the old address that the
   login moved, and return **no token**. The panel signs itself out and the
   admin signs in at the new address.

The current address keeps working the whole time: nothing about the account
changes until step 3 commits.

**Pending state** lives in a new table `admin_email_changes` (one row per
admin, replaced when a new change starts): `user_id`, `old_email`,
`new_email`, `stage` (`current` | `new`), `code_hash`, `expires_at`,
`attempts`, `created_at`. A new table comes from `create_all` under the schema
lock, so nothing goes in `_ADDITIVE_COLUMNS`.

**Binding.** Each code's hash covers `user_id | old_email | new_email | stage |
code`, and every step looks the row up by the session's own account and
requires the request's `new_email` to equal the row's. So a code can only
confirm the change, the admin and the stage it was issued for: a code from
change A fails against change B (starting B also replaces A's row), the
current-mailbox code cannot be replayed as the new-mailbox one, and another
admin's code is meaningless here.

**Reused from the login-code flow:** `get_password_hash` / `verify_password`
for hashing, `LOGIN_CODE_TTL_MIN` (10 min), `LOGIN_CODE_MAX_ATTEMPTS` (5 wrong
tries burn the change), `LOGIN_CODE_COOLDOWN_S` (60 s between starts),
`send_email`, and the `_code_locked` / `_note_code_failure` hour-long lock
(20 wrong codes) keyed `email-change:<user id>` — its own key, so wrong guesses
here can neither lock nor be reset by the login flow.

**Wrong codes are 400, not 401.** The panel's response interceptor signs the
admin out on any 401 from `/api/admin/*`; a typo must not end the session.

**Address already used by another account:** refused at start (and again inside
the step-3 transaction, against a race) with one fixed message, whichever account
holds it. Since .claude/workflow/acquire-409 that is the 409 every acquisition path
gives, "This email can't be used for an account yet. Contact support.", and start
checks everything confirm does (leftover rows too), not only accounts. (It was a
400, "That address can't be used for an admin sign-in".) It says
neither who has it nor whether it is a traveller or an admin. (An admin can list
users anyway, so existence is not the secret; the account is.) Nothing is mailed
to that address. Each refusal is audited (`admin_email_change_refused`) and counts
toward the same hour lock as a wrong code, so a session holder cannot use start
as an unlimited, silent "does this address have an account?" (added in review).

**The old PUT route is removed.** An old panel bundle still calling it gets a
405 and changes nothing. The panel ships with the backend change in one PR.

Rejected:
- *Confirmation link instead of a code at the new address* — needs a public
  unauthenticated route and a landing page; a code in the same dialog is
  simpler and equally bound.
- *Reuse `login_codes` with new purposes* — it has no column for the requested
  address, so binding would need a new column in `_ADDITIVE_COLUMNS` on a table
  the login path reads; a separate table keeps the login path untouched.
- *Keep the session alive after success (re-issue a token)* — the owner wants
  every session ended and a fresh sign-in at the new address.

## Scope

In: the three routes, the table, removing the PUT, the Settings page's
stepwise dialog, tests (pytest + Vitest), CI registration.

Out: cancelling a pending change explicitly (starting again replaces it; it
expires in 10 minutes); renaming the address in tables keyed by email (the old
route didn't either — unchanged behaviour); traveller email changes.

## Touched surfaces

- backend: `backend/main.py` (model near `LoginCode`, routes replacing
  `change_admin_login_email`), `backend/test_admin_email_change.py` (new),
  `backend/test_admin_otp_login.py` and `backend/test_session_limits.py` (their
  PUT tests now describe the new flow), `.github/workflows/ci-backend.yml`.
- admin_dashboard: `src/api.ts` (three calls replace `changeLoginEmail`),
  `src/pages/Settings.tsx` (stepwise `Modal`), `src/pages/Settings.test.tsx`.

## Data & API changes

New table `admin_email_changes`. Routes (all behind the admin gate, so a
code-signed Active admin session):

| Route | Body | 200 |
|---|---|---|
| `POST /api/admin/login-email/start` | `{new_email}` | `{status:"code_sent", stage:"current", new_email, expires_in_minutes}` |
| `POST /api/admin/login-email/verify-current` | `{new_email, code}` | `{status:"code_sent", stage:"new", new_email, expires_in_minutes}` |
| `POST /api/admin/login-email/confirm` | `{new_email, code}` | `{status:"ok", email, signed_out:true}` — no token |

Errors: 400 invalid address / same address / address unavailable / wrong,
used or expired code / no pending change; 429 start within cooldown or after
20 wrong codes in an hour.

Audit rows: `admin_email_change_requested`, `admin_email_change_current_verified`,
`admin_email_change_failed` (warning), `admin_email_change_locked` (critical),
`admin_login_email_changed` (kept name, now with old→new in `detail`).

## Rename switched off (owner decision, 2026-11-21)

The final step ships **disabled**: `ADMIN_EMAIL_RENAME_ENABLED = False` in
`main.py` makes `confirm` answer 409 "Changing the login email is temporarily
unavailable" before it reads the pending row or checks the code, so nothing is
written, no attempt is spent and nothing is mailed. The reason: a rename moves
`users.email` and the login codes, but trips, the wallet, Connect data and the
rest stay keyed to the old address, and an account that later registers that
address would inherit them. A separate PR stacked on this branch keys those
rows to the account id, re-keys them on rename, and lifts the guard by flipping
the flag. Steps 1 and 2 still run while it is off (as requested), so an admin
who tries gets both codes and then the 409 in the dialog.

## Risks & unknowns

- **Revocation reaches the GoYo app too.** The token version is per account, so
  if the admin's address is also signed in on a phone, that session ends as
  well. Same as "Log out everywhere"; intended.
- **Mail failure at step 2** leaves the change at stage `new` with a code nobody
  received; the admin starts again (60 s cooldown). Codes are never logged when
  a provider is configured (same rule as the login code).
- **Deploy order.** Cloudflare deploys the panel on merge; the backend is pulled
  by hand. Between the two, the new panel's calls 404 against the old backend
  (the change simply fails with an error toast) — no unsafe window either way.
