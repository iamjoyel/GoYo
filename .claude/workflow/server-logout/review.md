# Server-side sign-out: review

Phase 6 artifact · slug `server-logout` · 2026-09-25 · `/code-review high` on
`claude/cranky-pike-470859` (auth-touching)

## Found in the phase-4 stage-A reviews (all fixed before phase 6)

| # | Severity | Finding | Outcome |
|---|---|---|---|
| A1 | **Critical** | `backend/main.py` `logout`: re-issue trusted `bearer_email`'s 30 s per-worker version cache. A token revoked on another worker could be traded in for a live one, which undid the revocation. | Fixed. The presented `tv` must match the row read `FOR UPDATE`. Test `test_reissue_does_not_trust_a_stale_version_cache` (red → green). |
| A2 | **Critical** | `_bump_token_version` read-add-write in Python. A password change or suspension racing a re-issue wrote back the very version that token was minted at, so the re-issued token survived. | Fixed. The increment happens in SQL (`coalesce(tv,0)+1`) and is flushed immediately. Test `test_a_reissue_cannot_outlast_a_revocation_racing_it` (red → green). |
| A3 | **Major** | Lock-order deadlock after the fcm-push merge. The bump deleted `push_devices` before the `users` update reached the DB, while logout locks `users` first. | Fixed. The flush in the bump takes `users` first on every path. Reviewed: no cycle is left (vault → users → push_devices). |
| A4 | **Major** | Logout minted the re-issue from `user.token_version` re-read after the commit, so it could pick up a later revocation. | Fixed. It mints at `row_tv + 1`. |
| A5 | Major | The Flutter guard allowed `revokeSession` nested inside the passkey `if`, and allowed it without `keep:`. | Fixed. Both are asserted now. |
| A6 | Minor | Two backend test docstrings claimed more than the tests checked. The 500 case could not catch a missing status check. Guard 8 matched any mention. | Fixed. The tests were strengthened rather than the wording softened. |
| A7 | Minor | Stale comments: fcm `_bump_token_version` ("app never calls logout"), `PushService._unregister`, the `kLogoutTimeout` wording, and the `_logOut` doc overclaim. | Fixed. |

## `/code-review high` findings

| # | Severity | File:line | Finding | Outcome |
|---|---|---|---|---|
| 1 | **Major** | `backend/main.py` AccessGuardMiddleware | Logout counted against the per-IP `/api/auth/*` limit (15/min). The app swallows a 429 like any failure, so a sign-out from a busy carrier NAT left the token live. Logout has nothing to guess, since it acts only on a valid token. | **Fixed.** Logout is exempt. Test `test_logout_is_never_rate_limited` (red: 429 → green). |
| 2 | Minor | `auth_service.dart` `_revoke` | The 10 s timeout ends the wait but not the request. A logout stalled for more than 10 s that lands after the traveller has signed back in bumps the version and kills the new session. | **Deferred** (accepted risk in design.md). `package:http` cannot abort a request, and without per-device sessions (option D) the new token has the same version as the old one. The traveller sees one "sign in again". The window needs a stall of over 10 s plus an immediate re-sign-in. Finding 6's fix narrows it. |
| 3 | Minor | `backend/main.py` `_bump_token_version` | `_TOKEN_VERSIONS.pop` runs before the caller commits. A concurrent read can re-cache the old version, so the revoked token passes on that worker for up to 30 s. | **Deferred.** This predates the branch and falls inside the documented `_TV_TTL_S` trade. Fixing it means popping after commit in all 4 callers. Recorded as a follow-up. |
| 4 | Nit | `backend/main.py` `logout` | Signing out of the phone also signs the same email out of the admin dashboard. | **No change.** This is the intended "signs out everywhere" semantics, stated in the logout docstring. |
| 5 | Minor | `backend/main.py` `logout` | A malformed body gets FastAPI's 422, which contradicted "Always 200". | **Fixed** (docstring). Only the app calls this route, and it always sends valid JSON. |
| 6 | Minor | `auth_service.dart` `_revoke` | The re-read then save of the passkey is not atomic. A concurrent sign-in's `clear()` landing between them would be undone. | **Fixed.** `_completeOAuthSignIn` now waits for `pendingRevocation` before it decides the passkey, so the two can never interleave. A guard test was added. Its red state was shown against the HEAD source (0 matches). |
| 7 | Nit | `backend/main.py` `_bump_token_version` | The helper now flushes the caller's pending changes early. | **No change.** All 4 callers were reviewed in round 3. The docstring already says "Caller commits". |
| 8 | Nit | `backend/main.py` `logout` | The re-issue is a workaround for the passkey sharing the session token. The root fix is a device-bound credential. | **No change.** This is option D in design.md, out of scope. |

**Critical remaining: 0.** Major remaining: 0. The deferred items are Minor, and
each has a written reason.

## Phase 7 verification

| Component | Baseline (main @ caa23f2) | Final (d2418e8, on main @ 3f02616) |
|---|---|---|
| backend CI list | 722 passed, 7 skipped | **832 passed, 7 skipped**. The fcm-push merge added `test_push.py`, and this branch added 7 tests. |
| flutter analyze | No issues | **No issues** |
| flutter test | 608 passed | **635 passed**. fcm-push added tests, and this branch added 11. |

The first final backend run gave 812 passed and **20 errors** in
`test_connect_profile_fields.py`. That was a test-isolation bug this branch
introduced. `test_logout_is_never_rate_limited` fills the process-wide auth
limiter, and the next file in CI order registers in a module-scoped fixture,
which runs before that file's own per-test reset. It was bisected by deselecting
that one test, which brought the run back to 831 clean. The fix was for the
`test_auth_hardening.py` fixture to clear the limiter after each test as well
(`d2418e8`).

## Follow-ups

- `reset_password` mints its token from a version re-read after the commit (the
  same shape as A4). Spun off as a separate task chip.
- Finding 3 (cache pop before commit), which could fold into the same task.
- Option D (per-device sessions), which would retire finding 2 and finding 8.
- The admin dashboard's sign-out never calls `/api/auth/logout` either.
