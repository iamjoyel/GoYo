# Blocked address acquisition answers 409 everywhere — review

`/code-review high` over 581a105..25ce560 (tests fc86d77 + fix 25ce560). No CLAUDE.md applies.
6 findings, none critical.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | pre-existing | `signup_complete` burned (and committed) the signup code before `_claim_address`, so a blocked signup lost its code; a block that clears (the 120 s reuse fence) then read "Invalid or expired code" | **Fixed:** the delete goes in the account's own commit; `_claim_address`'s rollback keeps the code. Test `test_a_blocked_signup_keeps_its_code` (red first). |
| 2 | pre-existing | `signup/send-code` mailed a code for an address `complete` would always refuse | **Fixed:** send-code checks `_address_blockers` and answers the same 409 (audit detail `signup code: ...`). No oracle: the ticket proves the provider verified that mailbox. Tests for all four blockers plus a free address (red first). The app shows the message on the code step (`_sendCode` catches `AuthException`). |
| 3 | nit | A refused admin create-user was audited as actor `system` | **Fixed:** `_claim_address`/`_acquisition_held` take `actor`; `register_user` passes the admin. Test (red first). |
| 4 | nit | Start counts a `recently_released` refusal toward the hour lock, even when the admin released that address a minute ago themselves | **Kept:** confirm would refuse it as well; one strike in twenty, two minutes at most. |
| 5 | nit | The new test file left unbound `DeletedAccount` rows in CI's shared database (they turn `deletions_bound` off for later files) | **Fixed:** the autouse fixture deletes its `@acq.test` deletion records. |
| 6 | nit | admin-email-change/plan.md and review.md still quote the old 400; CODEBASE_MAP anchors moved | **Kept:** they are history; the two design.md files are updated; the map is re-anchored on its next refresh. |

## Verification

- Backend CI list locally (SQLite, `GOYO_SEED_SAMPLE=0`, `GOYO_NEARBY_DEV_CA=1`, R2/Resend blanked):
  at 25ce560 2527 passed, 30 skipped, 2 failed; after the review fixes 2534 passed, 30 skipped,
  2 failed (both times only the two expected `test_r2_client` failures,
  local botocore 1.35).
- Admin panel: `npx vitest run` 175 passed; `npm run lint` clean;
  `VITE_API_ORIGIN=https://api.goyonders.com npm run build` ok.
- Flutter: no app change, so not run.
- Ad-hoc file orders can fail `test_social_signin_claims` (`newcomer@example.com` left by
  `test_admin_create_user`) and `test_deletion_identity`. Neither fails in the CI order, and
  neither touches the changed code.
