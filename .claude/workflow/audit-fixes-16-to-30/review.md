# Security audit fixes (findings 16, 18, 19, 21 to 26 and 29) - review

`/code-review high` over `792ab97..HEAD` (ten finding commits, one per finding), plus what I
caught while building. The diff was read hunk by hunk and function by function (the session
claims, the socket loop, the voice routes, the alert hooks, the middleware change), every
caller of `create_session_token` and `decode_session_token` was traced, and each deleted
behaviour was matched to where it is re-established. There is no CLAUDE.md in the repository
or in the user profile. Phase 6 gate: **zero Critical findings**.

## Found while building (fixed before the review)

| # | What | How it was caught | Outcome |
|---|------|-------------------|---------|
| a | Refresh used to keep an admin's code session alive; `test_refresh_keeps_a_code_session_and_cannot_upgrade_another` failed once admin sessions became unrefreshable | The first run of the auth tests after the session change | The test now asserts the refusal (the intended change) and keeps its "cannot upgrade a plain session" half |
| b | My HTML-escaped alert body no longer contained the literal `User -> Admin` the promotion test looked for | The alert tests' first green run | Test fixed to expect the escaped form: the escaping is the behaviour |
| c | The websocket test would hang forever on a server that never closes the socket | Thinking through the red run | The close code is read on a daemon thread with a deadline, so a regression fails the test instead of hanging CI |
| d | Two of the new CORS tests (HEAD, OPTIONS) were added after the red run, so they had not been seen failing | Re-reading the red output | Confirmed on a throwaway app with the old wildcard config: HEAD and OPTIONS preflights answered 200, TRACE 400 (the control) |
| e | `npm audit` suggested a "fix" for the admin panel's ESLint chain that is a downgrade (typescript-eslint 8.14 against our 8.59) | Reading `fixAvailable` | Not applied; the chain has no real fix upstream and is listed as left |
| f | The test servers' `preview_stop` left their python children holding ports 5173 and 5174, so a restart silently bound elsewhere | A blank page on the reassigned port | Stragglers killed by name; `.claude/launch.json` was changed only for the run and reverted |

## Critical

None.

## Major

| # | Finding | Outcome |
|---|---------|---------|
| 1 | **The container change is not run anywhere before production.** `backend/Dockerfile:25`: the app now runs as uid 10001. If it writes outside `/app` (a library cache outside HOME that the grep for write paths could not see), the container crash-loops after the next `docker compose up -d` and the API serves 502 until the old image is put back. CI's `docker build` exercises the pinned base and the new `RUN` and `COPY` lines but never starts the container, and there is no Docker on this machine | **Deferred, needs the owner's eyes on the first deploy.** Mitigations in the change: HOME and `/app` belong to the user, every write path in the backend was grepped (`uploads/`, `coin_secret.key`, `goyo.db`, all under `/app`), `DEPLOY.md` lists the three-command check and how to put the previous `sha-<short>` image back |

## Minor

| # | Finding | Outcome |
|---|---------|---------|
| 2 | **The one-message rule for a voice clip is not atomic** (`_voice_clip_is_free_for`, a read before the insert). Two sends of one unattached key at once both pass. Only the uploader knows an unattached key, so only they can do it, and the harm is to their own two messages | **Skipped.** A partial unique index on `connect_messages(audio_url)` would close it; it needs a production duplicate check and a startup migration for a case only the owner of the clip can trigger |
| 3 | **A provider token without `email_verified` is now refused** (`_require_verified_email`). Google sends the claim with the email scope and Apple always does, so none is expected, but a path that omitted it would show "email is not verified" | **Accepted, watch after deploy.** It is the 401 Google already gave for an explicit false |
| 4 | **The app asks to renew every 12 hours in the last 23 days of a session** (`session_guard.dart:59`, `renewWhenLeft`): the server caps the new token at the absolute limit, so each renewal returns the same expiry and the app tries again | **Skipped.** Two small requests a day for at most 23 days, then the session ends softly. Fixing it means an app build |
| 5 | **Running the dashboard on localhost against the production API now needs `http://localhost:5173` in `GOYO_CORS_ORIGINS`** (`_cors_origins_for`, line 1889). Development on SQLite is unchanged | **Documented** in the code comment, `.env.example` and the commit message |
| 6 | **Alert caps are per process** (`_ALERT_CAPS`, line 1941). With `WEB_CONCURRENCY` above 1 each worker has its own allowance and the mail volume multiplies by the worker count | **Skipped.** Production runs one worker, and the multiplier is bounded (a few mails an hour per worker) |
| 7 | **A forced re-sign-in after 180 days of continuous use**, and after 12 hours for the dashboard | **By design, and settings** (`GOYO_SESSION_MAX_DAYS`, `GOYO_ADMIN_SESSION_HOURS`); the owner may overrule the defaults |

## Nit

- `test_alerts.py`'s state reset was a conditional expression used as a statement. **Fixed**
  (`_reset_state` clears the four stores directly).

## Outcome

Critical 0. Major: 1, deferred with its mitigation (a watched first deploy). Minor: 6, of which 1
is documented and 5 are skipped or accepted with reasons. Nit: 1 fixed.

## Verification

| Check | Result |
|---|---|
| Backend CI list, fresh venv on the pinned deps, in CI order | **1615 passed, 9 skipped** (PR #39's tree was 1547 passed, 9 skipped, so this is 68 new tests: 7 voice, 13 session, 3 socket, 13 sign-in claims, 15 CORS, 3 referral, 14 alerts) |
| Tests seen red first | 6 of 7 voice, 13 of 13 session, 2 of 3 socket (the third is a control), 7 of 13 sign-in claims, 5 of 15 CORS (plus HEAD and OPTIONS, shown on the old config), 2 of 3 referral, 11 of 14 alerts |
| `python -m py_compile backend/main.py` | passes |
| Admin panel | `npm run lint`, `npm run build` pass; `npm audit --omit=dev` 0; `npm audit` 20 down to 12 (all moderate, the ESLint chain) |
| Website | `npm run lint`, `npm test` (74 tests, on vitest 5), `npm run build` with prerender (the same seven pages, the same markup sizes) pass; `npm audit --omit=dev` 0; `npm audit` 23 down to 6 (all moderate, the ESLint chain) |
| Security headers | Each built site served with its `_headers`, Chrome's violation reporting on, and a deliberate outside request as the positive control: the dashboard (sign-in through the emailed code against a local backend, Dashboard, Analytics, Users, Feedback, Support, Safety, Settings) and the website (seven pages, chat widget opened) produced no violation; run again on the final builds after the dev-tool updates, with the same result. The sign-in also showed the new session: `amr` otp, 12 hours, `auth_time` present |
| Live pages | Neither carries a Cloudflare-injected script the policy would block |
| Workflows and compose | Every workflow, `dependabot.yml` and `docker-compose.yml` parse as YAML; `dependabot.yml` validates against the published Dependabot schema; each of the 13 pinned SHAs exists in its action's repository |
| Secret scan and whitespace | No key, token or connection string in the added lines; `git diff --check` clean |

Not run: the container (no Docker here; see Major 1), the 9 Postgres-only tests (CI runs them), the
VM, the Dependabot service itself, and any real device. The Cloudflare `_headers` behaviour is the
documented one but was exercised here through a stand-in server that applies the same file.
