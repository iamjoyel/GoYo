# Security audit fixes (findings 16, 18, 19, 21 to 26 and 29) - design

Written alongside the build. Production security fixes, so the workflow's hotfix path applies
(phases 2, 5, 6, 7). Source: the read-only audit of 2026-10-31 (memory
`goyo-security-audit-2026-10-31`). The owner said "fix the pending fixes", which this reads as
every finding still open that is code or repository configuration: **16, 18, 19, 21, 22, 23, 24,
25, 26, 29**, and the owner-only part of 30. Findings 27 and 31 to 33 are advice or accepted risk
and nothing was changed for them. Built on its own local branch, `claude/audit-fixes-pending`,
cut from PR #39's head (`792ab97`) so that PR stays exactly as reviewed; one commit per finding.
Nothing is pushed or deployed.

| Finding | Done here | Left |
|---|---|---|
| 16 admin and website send no security headers; 30-day admin token | yes: `_headers` for both sites; an admin session is 12 hours | - |
| 18 little detection | yes, opt-in: alert emails | an uptime check and error tracking (outside the repo) |
| 19 session model | yes: absolute lifetime, socket re-check | - |
| 21 media URLs and voice clips | the voice-clip half | public media URLs are the bucket's design |
| 22 sign-in hardening | `email_verified` on both providers | the nonce (needs a new app build) |
| 23 referral links name `goyo.app` | yes | - |
| 24 container and host hygiene | non-root, digests, no capabilities | limits (need `docker stats`), the VM-side items |
| 25 CORS | yes | - |
| 26 CI/CD | yes: SHA pins, token scopes, Dependabot | swapping the release action for `gh release create` |
| 29 dev-only npm advisories | 43 down to 18 | the ESLint to minimatch chain has no upstream fix |
| 30 Firebase key restriction | no | Google Cloud console, the owner's: steps below |

## Problem and approach

- **#21.** `connect_voice_upload` filed a clip under a bare uuid and `connect_chat_send` checked
  only the *shape* of the reference. Retracting or expiring a message deletes the object its clip
  points at, so a member could attach a clip someone else sent (the key is in their copy of the
  chat) to a message of their own, retract it, and delete the original. Two rules: a clip belongs to
  one chat (its key now carries the match id, `voice/<match>-<uuid>.bin`) and to one message
  (a send is refused when any message already carries it). Both refusals, and a malformed key,
  answer with the same 400, so none says where a clip is. A clip uploaded before this has no chat
  in its name: it still sends, once (it may be in flight at deploy), and its one-message check
  looks in every chat, which is what protects every clip that exists today. No schema change; the
  app passes the key back unread. *Not done:* making the one-message rule atomic with a partial
  unique index. Only a clip's uploader knows an unattached key, so the race (two sends of one's own
  clip at once) can only hurt that person.
- **#19 and the token half of #16.** A token was renewable for as long as it was used. Every token
  now carries `auth_time` (when the sign-in that began the session happened). Refresh, logout's
  re-issue, a password change and a login-email change carry it forward; only a fresh sign-in
  stamps it. A session ends `GOYO_SESSION_MAX_DAYS` (default 180) after that however it was
  renewed, and no token outlives it (`exp` is capped, and `decode_session_token` refuses an old
  session whatever its `exp`). An admin's code-signed session (`amr` "otp") ends after
  `GOYO_ADMIN_SESSION_HOURS` (default 12) and `/api/auth/refresh` refuses it: the code renews it.
  A token from before the claim keeps working and its first renewal starts the clock, so the deploy
  signs nobody out. The app needs nothing: `SessionGuard` already lets a refused session go softly,
  and near the limit a renewal returns the capped expiry. The live socket checked its token once, on
  the first frame; it now reads it again every 60 s with the HTTP decode and closes (1008) on
  expiry, revocation or age. *Not done:* the "revocation is skipped while the database is down"
  half. It is a deliberate fail-open (a blip must not sign everyone out), and every route that
  matters needs the database anyway.
- **#16.** Each project gets `public/_headers` (Vite copies it to `dist/`, Cloudflare Workers static
  assets applies it): a CSP, `frame-ancestors 'none'` and `X-Frame-Options`, HSTS, nosniff, a
  referrer policy and a permissions policy. Admin: scripts only from itself, connections to itself and
  `api.goyonders.com` (the origin in the live bundle), Inter from Google Fonts, images from any https
  origin (user photos live on our bucket and on Google). Website: itself only (no external script,
  style, font, image or request exists; the JSON-LD blocks are data). Checked in a real browser with
  violation reporting on, with a deliberate outside request as the positive control.
- **#22.** Google's check was `email_verified is False`, so a missing claim passed; Apple's claim was
  never read. One helper accepts only `true` or `"true"` and 401s everything else. *Not done:* the
  nonce. It needs the app to generate one per attempt, hash it to Google or Apple, and send it
  back, with a window in which old builds still sign in. It buys replay protection for an ID token
  that leaked inside its hour of life.
- **#25.** The localhost dev origins now come only with a SQLite database; a managed database admits
  `GOYO_CORS_ORIGINS` alone. Methods are GET, POST, PUT, PATCH, DELETE and headers Authorization and
  Content-Type (the dashboard's, the only ones it sends).
- **#23.** The refer-a-friend link and text named `goyo.app`, which nothing here owns or serves (no
  app link handling, no page). They now name `https://goyonders.com/?ref=<code>`, the home page, which
  carries the Play badge; the website has no `/join` page, so a link to one would 404.
- **#26.** All 24 `uses:` lines are pinned to the commit their tag points at (13 actions, each
  confirmed through the GitHub API); `cd.yml`'s token is read-only except in the `release` job; the
  four CI workflows get an explicit `contents: read`; `.github/dependabot.yml` keeps the pins and the
  dependencies current (grouped weekly PRs, monthly for Docker), checked against the published
  schema. Flutter's pub packages are left out (beta ecosystem; a config error would stop the rest).
- **#24.** The image runs as `goyo` (uid 10001, home `/app`); the Python base and Caddy are pinned to
  digests (Dependabot proposes the next); the backend drops every capability and cannot gain one.
  Everything the server writes lands in `/app` (grepped), which `goyo` owns.
- **#18.** `GOYO_ALERT_EMAIL`, when set, gets a short email for a critical audit row, an admin
  sign-in, a flood of refused admin calls (more than 20 sources a minute, or one held back 50 times)
  and a burst of server errors (20 in five minutes). Capped per kind, sent on its own thread, never
  names the traveller an event concerned.
- **#29.** `npm audit fix` (no `--force`) in each project: 132 packages in the website's lockfile and
  52 in the admin panel's, all dev, none production; vitest 3 to 5 on the website (the route off the
  critical tinypool); vite 8.0.12 to 8.3.5 on the admin panel.

## Owner steps (not code)

- **#30** Firebase Android key: Google Cloud console, APIs and Services, Credentials, the Android key
  that is in `google-services.json`, "Application restrictions: Android apps", add package
  `com.goyonders.goyo` with the SHA-1 of the Play App Signing key and of the upload key (Play Console,
  App integrity). The key is public by design; the restriction stops it being used from other apps.
- **#15** make the backend image's GHCR package private once the VM is logged in with a read-only
  token (steps in `DEPLOY.md`).
- **#17, the rest** a dedicated runtime database role, and the Data API and Auth sign-up toggles.
- **#18** an uptime check on `https://api.goyonders.com/`; set `GOYO_ALERT_EMAIL`.
- **#24** memory and CPU limits in compose, from `docker stats` on the VM; the VM-side items in the
  finding (an old `.env` backup, the SSH key in Downloads, the keystore and `.env` held on one machine).

## Scope

In: the ten findings, their tests, the CI list, the docs they touch. Out (not approved or not
possible): 27 and 31 to 33, the nonce, the owner steps above.

## Touched surfaces

- backend: `main.py` (session claims and limits, the socket loop, `_voice_clip_is_free_for`,
  `_require_verified_email`, `_cors_origins_for`, `SITE_URL`, the alert block and `_note_server_error`),
  `Dockerfile`, seven test files (six new, `test_connect_websocket.py` and `test_admin_otp_login.py`
  extended or changed), `.env.example`.
- admin panel and website: `public/_headers`, `package.json` and lockfile, the website's
  `vitest.config.js`.
- repository: `.github/workflows/*`, `.github/dependabot.yml`, `docker-compose.yml`, `DEPLOY.md`,
  `PRODUCTION_CHECKLIST.md`.

## Data and API changes

No schema change. Session tokens gain an `auth_time` claim. Voice clip keys gain the match id. New
optional settings: `GOYO_SESSION_MAX_DAYS`, `GOYO_ADMIN_SESSION_HOURS`, `GOYO_ALERT_EMAIL`. Behaviour:
a session is refused after its limit; an admin session cannot be refreshed; a clip cannot be attached
twice or to another chat; a sign-in token needs a true `email_verified`; CORS is narrower; invite links
name goyonders.com.

## Risks and unknowns

- **The container change is not run here.** There is no Docker on this machine and CI only builds the
  image. `DEPLOY.md` asks for a watched first deploy and says how to put the previous image back.
- **A forced re-sign-in after 180 days** of continuous use, and after 12 hours for the dashboard. Both
  are settings.
- **A provider token without `email_verified`** is now refused. Google sends it with the email scope
  and Apple always does, so none is expected; the 401 is the same one Google already gave.
- **CORS:** running the dashboard on localhost against the production API now needs
  `http://localhost:5173` in `GOYO_CORS_ORIGINS`.
- **Dependabot** will open pull requests; nothing merges itself.
- **Not deployed, nothing pushed.** Backend changes go live on push and VM pull; the two sites'
  headers and dependency updates go live when this merges (Cloudflare builds main).
