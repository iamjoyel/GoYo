# Admin login-email change — plan

Branch `fix/admin-email-change`, worktree `.worktrees/admin-email-change`, from `a9140c1`.

The design follows the brief the starting session gave word for word; the one open
decision it left (an address already in use) is settled in `design.md`. Built inline
rather than by a subagent per task: one auth flow across two files, where the review
that matters is the `/code-review high` pass at the end.

## Baseline (before any change)

- backend: the full `ci-backend.yml` list with the CI env plus blank `GOYO_R2_*` and
  `GOYO_RESEND_API_KEY`: **2074 passed, 10 skipped, 2 failed**, the two known local R2
  failures (`test_r2_client.py::test_config_checksums_only_when_required`,
  `::test_put_object_is_a_plain_put_with_no_crc_trailer`), which CI does not hit.
- admin_dashboard: `npm run lint` clean · `npm run test:run` 16 files / 154 passed ·
  `npm run build` built.

## Backend

### Task 1 — failing tests
- **Files:** `backend/test_admin_email_change.py` (new); `.github/workflows/ci-backend.yml`
  (add it after `test_admin_otp_login.py`).
- **Change:** tests for: start mails the current address and changes nothing; the
  stolen-session case (session only, no mailbox: start + guessed codes, the PUT route,
  skipping straight to confirm — all leave the address as it was); wrong, reused,
  expired and over-attempt codes refused with 400 (never 401); change A's code against
  change B; the current-mailbox code replayed at confirm; another admin's change;
  address in use refused with the same message for a traveller and an admin and nothing
  mailed there; success switches the address, revokes the old token, returns no token,
  burns login codes and the pending row, notifies the old address, and the new
  address can then sign in with a code while the old one cannot; the old address keeps
  signing in while a change is pending.
- **Verify:** `pytest test_admin_email_change.py -q` → fails (routes 404/405).

### Task 2 — model + routes
- **Files:** `backend/main.py`: `AdminEmailChange` model after `LoginCode`; replace
  `AdminEmailSchema` + `change_admin_login_email` with the start / verify-current /
  confirm routes and their helpers.
- **Verify:** `python -m py_compile main.py`; Task 1 file green.

### Task 3 — the two PUT tests elsewhere
- **Files:** `backend/test_admin_otp_login.py:317`, `backend/test_session_limits.py:255`.
- **Change:** the first now asserts the PUT no longer switches anything; the second that
  the completed change hands back no token (so it cannot extend a session).
- **Verify:** both files green; then the whole CI list.

## Admin panel

### Task 4 — failing Vitest
- **Files:** `admin_dashboard/src/pages/Settings.test.tsx`.
- **Change:** replace the old login-email test: the dialog walks start → current code →
  new code; the final step signs the tab out and stores no token; a wrong code keeps
  the dialog on its step; nothing is sent for an invalid or unchanged address.

### Task 5 — api + dialog
- **Files:** `admin_dashboard/src/api.ts` (`startLoginEmailChange`,
  `verifyLoginEmailCurrent`, `confirmLoginEmailChange` replace `changeLoginEmail`);
  `admin_dashboard/src/pages/Settings.tsx` (the panel's button opens a `Modal` with
  three stages; on success `auth.logout()` + an info toast).
- **Verify:** `npm run lint`, `npm run test:run`, `npm run build`.

## Finish
- `/code-review high`, write `review.md`, fix, re-run everything, commit via
  `git commit -F`, push, open the PR against `main`. No merge, no deploy.
