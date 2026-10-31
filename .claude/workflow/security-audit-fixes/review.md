# Security audit fixes (findings 1, 2, 5) - review

`/code-review high` over `2a3053c..HEAD` (three fix commits), plus two defects I found
myself while writing the tests. Phase 6 gate: **zero Critical findings**.

## Found while building (fixed before the review)

| # | What | How it was caught | Outcome |
|---|------|-------------------|---------|
| a | First guard raised from `receive`; FastAPI rewrites any exception raised while parsing a body as `400 "error parsing the body"`, so the 413 never left | The integration test (valid multipart, streamed) failed with the guard in place; unit tests passed | Fixed: the guard now signals a disconnect and replaces the app's answer |
| b | Duplicate `Content-Type` headers hid a urlencoded one (`dict()` keeps the last; Starlette reads the first) | Wrote the test before fixing | Fixed: every copy of each header is read |
| c | Refusing every urlencoded request would have broken axios's body-less POSTs (`Content-Length: 0`) in the admin panel | Reasoning about axios defaults, then a failing test | Fixed: only a non-empty or chunked urlencoded body is refused |

## Critical

None.

## Major

| # | Finding | Outcome |
|---|---------|---------|
| 1 | `_find_oauth_user` still links a Google/Apple sign-in to any existing account with the same address, so accounts squatted through the old open route before this deploys stay exploitable | **Deferred, needs the owner.** Code cannot tell a squatted row from an admin-added one. Recommended: before deploy, list accounts with no date of birth (OAuth sign-up always records one), and delete or reset any the owner does not recognise. Optional hardening later: an `email_verified` flag on `users` that `_find_oauth_user` requires |
| 2 | `limit`/`radius_km` on Discover and Nearby are unbounded | **Deferred, out of scope.** Authenticated only, and the address route is closed. Cheap to cap in a follow-up |
| 3 | The ownership guard still ignores actor values without an "@" (the root cause of finding 1) | **Deferred, recorded in design.md.** Changes behaviour for every route and for app builds this session cannot test |
| 4 | A chunked JSON body could be buffered up to 9 MB before Sanitization's 2 MB check | **Fixed** in this review: the guard applies `MAX_JSON_BODY_BYTES` to JSON. Red test first (`test_a_chunked_json_body_is_cut_off_at_the_json_cap_not_the_upload_cap`) |

## Minor

| # | Finding | Outcome |
|---|---------|---------|
| 5 | `except Exception` after the cap is crossed hides unrelated errors without a log line | Skipped. The answer is a 413 either way; a debug log can come with the next guard change |
| 6 | `_ip_rate_limited` clears its whole store past 10,000 keys and is per worker | Skipped. Pre-existing shared helper (feedback and telemetry use it); changing it is its own task |
| 7 | Guard refusals carry no CORS headers, so a browser shows a network error (an admin upload over 9 MB) | Skipped, documented in the guard's docstring and design.md. Only abusive or over-limit requests reach it |
| 8 | No test for PUT/PATCH/DELETE end to end or a websocket through the full stack | **Partly fixed**: urlencoded refusal on PUT, PATCH and DELETE is now tested through the real app. The websocket pass-through is covered against a stand-in app only |

## Outcome

Critical 0. Major: 1 fixed, 3 deferred with reasons above. Minor: 1 partly fixed, 3
skipped. Re-run after the fixes: see the verification in the session report.

## Round 2: findings 3 and 4 (`/code-review high`, uncommitted diff)

Critical: none.

| # | Finding | Outcome |
|---|---------|---------|
| 1 | The Analytics "Failed admin logins" tile counted only `admin_login_failed`, which the password route no longer writes for admins; code failures and refused password attempts were not counted, so it would read 0 while codes were guessed | **Fixed**, red test first |
| 2 | The emailed code is now the only admin sign-in but still has the attempt-cap reset (audit finding 8) | **Deferred**, not approved; should be next |
| 3 | The admin API still accepts a token minted by Google/Apple sign-in on an Admin-role account | **Deferred**, owner's decision (see design.md) |
| 4 | The startup refusal can crash-loop production if its real settings are off | **Not changed**, it is the requested behaviour; value-free pre-deploy check in the PR |
| 5 | The mail provider is a single point of failure for admin access; no break-glass | **Deferred**, owner's decision |
| 6 | `production_config_problems` reads `key_service._WRAP_DEV_DEFAULT` (private name) | Skipped, tests reference the same name |
| 7 | PRODUCTION_CHECKLIST still told the owner to change the admin password | **Fixed** |
| 8 | A comment overclaimed timing parity with a wrong password | **Fixed** (comment now exact) |

Also verified in the browser pane: the login page shows only the email-code form, no
password field, no console errors.

## Round 3: code-only admin API and the attempt cap (`/code-review high`, uncommitted diff)

Critical: none.

| # | Finding | Outcome |
|---|---------|---------|
| 1 | The per-address lock lets anyone who knows the admin email keep the admin out for an hour at a time | **Deferred**, the inherent price of a lockout; stated in the code comment and the PR. A per-IP dimension or alerting is the owner's decision |
| 2 | The counter is in memory and per worker; a restart resets it and N workers multiply it | **Deferred**, production runs one worker, same as the password lockout; a database-backed counter needs a schema change |
| 3 | `refresh` / `logout` reissue carry `amr` forward, so one code sign-in plus refreshes keeps an admin session alive (audit finding 19) | **Deferred**, the existing sliding-session model |
| 4 | Two JWT decodes per admin request; an audit row per refused request (audit finding 9) | **Deferred**, finding 9 not approved; the decode cost is negligible |
| 5 | A locked address writes an `admin_code_throttled` row on every request-code call | **Deferred** with finding 9 |
| 6 | The cap tests used real bcrypt per attempt and added ~35 s to CI | **Fixed**, a `fast_codes` fixture; the file runs in ~14 s |
| 7 | No test that locking one address leaves another admin alone | **Fixed**, `test_locking_one_address_leaves_another_admin_alone` |
