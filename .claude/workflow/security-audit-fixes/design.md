# Security audit fixes (findings 1, 2, 5) - design

Written alongside the build. These are production security fixes, so the workflow's
hotfix path applies (phases 2, 5, 6, 7). Source: the read-only audit of 2026-10-31
(report given in the session; summary in memory `goyo-security-audit-2026-10-31`).
The owner approved findings 1, 2 and 5 and nothing else. One branch
(`claude/security-audit-4efb2d`), one commit per finding.

## Problem

1. **Anonymous harvest of travellers and their addresses.** `GET /api/connect/search`
   never checked who was asking: `OwnershipGuardMiddleware` only treats a query value
   as a claim when it contains an "@", and the handler neither called `require_self`
   nor loaded the caller's profile (Discover and Nearby do, which is why only search
   leaked). `POST /api/connect/block` and `/unblock` also returned `blocked_email`, the
   real address behind an opaque handle, to any signed-in account.
2. **Anyone could create an account for any address.** `POST /api/auth/register` was
   public. A squatter registers a victim's address with their own password; when the
   victim later signs in with Google or Apple, `_find_oauth_user` matches on the
   address and puts them in the squatter's account, which stays open to the password.
3. (finding 5) **Unauthenticated request-body DoS.** Starlette 1.0.0 ignores form
   limits for urlencoded bodies (GHSA-82w8-qh3p-5jfq), FastAPI parses a Form/File
   body before the route's `require_self` runs, and nothing capped any body's size.

## Approach

- **#1.** `connect_search` calls `require_self`, returns at most 30 results (the app's
  own page size; it never sends `limit`) and allows 60 searches a minute per account
  (the app searches 350 ms after the last keystroke). It reuses `_ip_rate_limited`,
  keyed by account. `block`/`unblock` return the status only; every Dart caller checks
  the status code and nothing else.
  *Rejected:* making the ownership guard treat any non-empty actor value as a claim.
  It is the right fix for the class, but it changes behaviour for every route and for
  app builds this session cannot test. Left as a follow-up.
- **#2.** The handler moves to `POST /api/admin/users`: gated by
  `AccessGuardMiddleware` (an Active Admin token), audited as `user_create`. The only
  caller was the admin panel's Add user form, which is how a second admin is
  onboarded (add the user, then promote the role), so the route moves instead of going.
  *Rejected:* keeping the path and checking for an admin inside the handler. A check
  every new route has to remember is the failure that caused #1.
- **#5.** Three layers. (a) Caddy `request_body { max_size 10MB }`. (b)
  `RequestBodyGuard`, a pure-ASGI middleware just inside `MetricsMiddleware`: it
  refuses `application/x-www-form-urlencoded` (415; no route takes one, and the Dart
  clients and the admin panel send JSON or multipart only), refuses a declared
  `Content-Length` over `MAX_REQUEST_BODY_BYTES` (9 MB) without reading a byte, and
  counts a chunked or lying body as it arrives. (c) The Starlette upgrade is finding 6,
  which was not approved; refusing urlencoded makes the bug unreachable meanwhile.
  (b) exists because Caddyfile changes need `docker compose restart caddy`, while a
  backend deploy does not.
  **Lesson recorded:** the first version raised an exception out of `receive` once the
  cap was crossed. FastAPI catches any exception raised while it parses a body and
  rewrites it as `400 "There was an error parsing the body"`, so the guard never saw
  it (the integration test caught this; the unit tests did not). The guard now tells
  the app the client disconnected, which every layer already handles, and replaces
  whatever the app answers with one 413.

## Scope

In: the three findings above, their tests, the CI list, the admin panel's one call,
the Caddyfile, the codebase map's auth and middleware lines.

Out: finding 6 (dependency upgrades, including Starlette), the guard tightening above,
`limit` caps on Discover and Nearby (authenticated and no longer a route to addresses),
finding 13 (the legacy `target_email` path), everything else in the audit.

## Touched surfaces

- backend: `main.py` (search route, block/unblock returns, register route, guard class,
  constants, one `add_middleware`), three new test files, three test helpers that used
  the public register route only to make a user (`test_auth_hardening.py`,
  `test_session_refresh.py`, `test_connect_profile_fields.py`).
- admin_dashboard: `src/api.ts`, one call (`register` now posts to `/api/admin/users`).
- infra: `Caddyfile` (`request_body`), `.github/workflows/ci-backend.yml` (test list).
- docs: `CODEBASE_MAP.md`.

## Data & API changes

No schema or migration changes.

- `POST /api/auth/register`: removed (404/405).
- `POST /api/admin/users`: new, admin token required, same body and validation as the
  old route, audit row `user_create`.
- `GET /api/connect/search`: 401 without the caller's own token; at most 30 profiles;
  429 past 60 searches a minute per account.
- `POST /api/connect/block` and `/unblock`: `{"status": "blocked"|"unblocked"}` only.
- Any POST/PUT/PATCH/DELETE: urlencoded body -> 415; body over 9 MB -> 413.

## Risks & unknowns

- **Deploy order for #2.** The backend and the admin panel deploy separately. Between
  the two, the Add user form fails (404 or 405). Rare feature, nobody is locked out.
- **The Caddyfile is untested here** (no Docker on this machine). The directive is the
  documented `request_body { max_size ... }`, but a syntax error would stop Caddy when
  it is restarted. Check it with `docker compose exec caddy caddy validate --config
  /etc/caddy/Caddyfile` before the restart, or watch `docker compose logs caddy`.
- **Guard refusals carry no CORS headers**, so a browser shows a network error rather
  than the 413. Only abusive requests reach it, and an image between 8 and 9 MB still
  gets its route's readable 400. An admin-panel upload over 10 MB now fails at Caddy
  the same way.
- **Old app builds** that read `blocked_email` from a block response (none in the
  current source) would see it missing.
- **Existing password accounts** made through the old open route cannot be told apart
  from admin-added ones by code. The owner may want to look at accounts with no date of
  birth: OAuth sign-up always collects one.

## Round 2: findings 3 and 4 (owner: "admin can only login with otp")

- **#4.** `POST /api/auth/login` refuses the Admin role: the same 401 and body as a wrong
  password, the password still compared with bcrypt, counted toward the lockout, and
  audited as `admin_password_login_refused` (warning). The emailed code (`request-code` /
  `verify-code`) is the only way an admin signs in through the dashboard. The dashboard's
  password form and `api.login` are gone. The Analytics "Failed admin logins" tile now
  counts `admin_login_failed`, `admin_code_failed` and `admin_password_login_refused`,
  because with the code as the only way in the old event alone would read 0 forever.
  *Not done, the owner's call:* Google/Apple sign-in on an Admin-role account still mints
  a token the admin API accepts. Blocking it would also lock the owner out of the app
  with the same account; OTP-only for the whole API needs a token claim for how the
  token was minted, checked in AccessGuard.
- **#3.** `production_config_problems(env, database_url)` runs before the engine is built.
  For any database that is not SQLite the process exits ("refusing to start") unless
  GOYO_JWT_SECRET and GOYO_KEY_WRAP_SECRET are 32+ characters and not the built-in
  defaults, GOOGLE_CLIENT_IDS is non-empty and GOYO_SEED_SAMPLE is off. Seeding now
  defaults to off. `seed_admin.py` has no default password (random, never shown).
  *Rejected:* a Google-audience check inside `_verify_google_token` itself. Development
  (SQLite) keeps the skip; production is covered at startup.
- **Risk.** A production environment that does not meet the rule crash-loops on its next
  restart. Check it first with a value-free command (in the PR description).

## Round 3: closing the code-only gaps (owner chose "close the OTP gaps first")

- **The admin API takes only a session the emailed code produced.** A session records
  how it signed in as an `amr` claim (RFC 8176); `verify_login_code` stamps `"otp"`, and
  `AccessGuardMiddleware` requires it on `/api/admin`. Google/Apple sign-in on an
  Admin-role account, and every admin session issued before this deploys, now get the
  usual 401 there (the audit row says "not signed in with an emailed code") while still
  working for the app. It is an allowlist on purpose: a mint path that forgets the claim
  costs an admin a fresh sign-in, where a denylist would have failed open.
- **Every re-issue of a session passes `amr` on and none grants it:** `refresh`,
  `logout` with `reissue`, the password change and the login-email change. The tests
  were written first and the four re-issue ones went red once the gate existed, which
  is what proved the carry was needed.
- **The code attempt cap now holds (audit finding 8).** The count lived on the code row
  and the row was deleted when its guesses ran out, so both the cumulative cap and the
  60 s resend cooldown restarted every cycle; a resend also copied the old count into the
  new row. Wrong codes are now counted per address over an hour in `_CODE_FAILURES`
  (20 locks the address: nothing is mailed, nothing accepted, one critical audit row,
  `admin_code_locked`), and each code starts with its own five guesses.
  *Trade-off, stated:* anyone who knows the admin address can force that lockout, for up
  to an hour at a time. A backend restart clears it; the counter is in memory and per
  worker, like the password lockout.
- **Risks.** Existing dashboard sessions end when this deploys (one new code sign-in).
  Ten test helpers that minted plain admin tokens now mint `amr="otp"` ones.
