# Admin login-email change — review

`/code-review high` over `main...fix/admin-email-change` (commits 2822e2b, 6ec54c7).
7 findings, **none Critical**. Each fix landed with a test that failed first
(run against the reviewed code, then against the fix).

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | `start` checked the new address with the old ad-hoc test ("an @ and a dot") instead of the shared `validate_email_format`, so `a b@x.io`, `x@y.io, owner@…` or a 10 kB string could become the sign-in address and a Resend recipient (`main.py`, start) | **Fixed**: shared validator (shape + 254 cap), still answered "Enter a valid email address". 4 parametrised cases, all red before |
| 2 | Major | `admin_email_changes.user_id` was not unique, and start's `FOR UPDATE` locks nothing when no row exists, so two racing starts both inserted and verify picked either row | **Fixed**: `unique=True`; the losing insert's `IntegrityError` answers 429 "Wait a minute". New table, so `create_all` builds it with the constraint (nothing in `_ADDITIVE_COLUMNS`). Test red before |
| 3 | Major | The dialog could be closed while a request was in flight; a confirm landing after that revoked every session with nothing on screen | **Fixed**: `close()` does nothing while busy, and the three calls carry a 30 s timeout so a hung request can never trap the dialog. Vitest red before |
| 4 | Minor | The "address already in use" check ran before the lock and was not audited: an unlimited, silent "has this address an account?" for a session holder | **Fixed**: the lock is checked first; a refusal writes `admin_email_change_refused` and counts toward the same hour lock as a wrong code. Test red before |
| 5 | Minor | Abandoned pending rows (two addresses each) were never purged | **Fixed**: retention policy `admin_email_changes` on `expires_at`, the login code's 24 h grace. Swept-and-kept tests; the swept one red before |
| 6 | Nit | `func.lower(User.email)` in `_address_taken` cannot use the `users.email` index | **Skipped**: deliberate. Older rows may not be lower-case (`_bump_token_version` says so), and a missed match here would let two accounts claim one address. It runs once per start and once per confirm |
| 7 | Minor | No tests for a failed send or for losing the race at the final write | **Fixed (tests)**: a failed send with a provider configured never prints either code; a failed old-address notice does not undo the change; losing the race at the write rolls back everything, revocation included. Writing this test also moved the whole final write inside the `try`: the unique index can fire at any autoflush after the address is set, not only at `commit` |

## Checked by hand

Local backend (`dev_sqlite.py`, no mail provider, codes printed) and the panel's
dev server, from this worktree: signed in as the seeded local admin, opened
Settings → Change login email, a wrong code showed "That code is wrong or has
expired" in the dialog and kept the session, the right codes moved through both
steps, confirm landed on "Sign in again with …", and that button returned to the
login screen. Server log: `start 200`, `verify-current 400` then `200`,
`confirm 200`.

Seen while doing it, not changed: `Modal` focuses its first focusable element,
which is the header's close button, so typing straight after opening goes
nowhere and Enter closes the dialog. That is every dialog in the panel, not this
one; worth a separate look.
