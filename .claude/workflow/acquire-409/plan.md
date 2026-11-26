# Blocked address acquisition answers 409 everywhere — plan

Branch `fix/acquire-409`, worktree `.worktrees/acquire-409`, from main 581a105.

### Task 1 — red tests
- **Files:** `backend/test_address_acquisition_409.py` (new), `.github/workflows/ci-backend.yml`
  (registered after `test_saved_place_check.py`).
- **Verify:** the file alone at 581a105: 23 failed (400 or 200 where 409 is due, or the old
  message), 5 passed (bad-input and free-address controls).

### Task 2 — one refusal helper, 409 at every refusal
- **Files:** `backend/main.py`
  - `ADDRESS_UNAVAILABLE` reworded to fit a rename too; new `_acquisition_held(db, address,
    reasons, context)` (rollback, audit `address_acquisition_held`, return the 409);
  - `_claim_address` and `_move_account_email` raise it;
  - `confirm_admin_email_change`: the taken pre-check and the IntegrityError race raise it;
  - `start_admin_email_change`: `_address_blockers` instead of `_address_taken`, 409, still
    audited `admin_email_change_refused` (detail now names the reasons) and counted;
  - `register_user`: the exact-case "Email already registered" / "...recover it" pre-check goes;
    `_claim_address` answers;
  - `EMAIL_CHANGE_UNAVAILABLE` removed.
- **Verify:** the new file green; `test_admin_email_change.py`, `test_admin_create_user.py`,
  `test_account_ownership.py` updated where they pinned 400 (the email-change file's
  `_address_blockers` stub now still reports `held`; the ownership leftovers test stages its
  leftovers after start, through a `before_confirm` hook).

### Task 3 — clients and notes
- **Files:** `admin_dashboard/src/pages/Settings.test.tsx` (409 at start, 409 at confirm keeps
  the step and the session), `admin_dashboard/src/pages/Users.test.tsx` (409 on Add user shows
  the server's words, keeps the form). No panel or app code change: both show `detail` for any
  non-401/non-200.
- account-id-ownership/design.md and admin-email-change/design.md: the status and message.
- **Verify:** `npx vitest run`, `npm run lint`, `VITE_API_ORIGIN=https://api.goyonders.com npm run build`.

### Task 4 — whole backend list, review, PR
- The CI list locally (SQLite, R2/Resend blanked), `/code-review` high, `review.md`, PR.
