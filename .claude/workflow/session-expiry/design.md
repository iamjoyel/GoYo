# Session expiry — design

## Problem

Signed-in testers open GoYo and Home says **"We couldn't reach GoYo — Check your
connection and try again."** "Try again" never helps. Their internet works, and only
reinstalling helps. Nothing on their phone is broken. Their **30-day session token has
expired**, and the app has no way to renew it or notice that it died:

- The backend mints every session token with `exp = now + 30 days`
  (`backend/main.py` `create_session_token`, ~1710). No route renews one: `/api/auth/*`
  has register, login, codes, logout, google, apple and signup, and nothing else.
- The app treats "signed in" as `user_email` being present in SharedPreferences
  (`flutter_app/lib/main.dart` `_checkAuth`, ~312) and never looks at the token. A dead
  token therefore leaves the app looking signed in, indefinitely.
- Every request that names the account (`?email=`, `/users/{email}/…`) is refused by
  `OwnershipGuardMiddleware` with **401 "Please sign in again to continue"**.
- On any non-200/304 response, `ApiCache.get` returns the stale copy it holds. With no
  copy it returns null, and Home renders null as the full-page **offline** card
  (`flutter_app/lib/home_page.dart` 425–432, 676–701). That copy is missing on a first
  launch under the `home:<email>` key (+41 onward). On +40 the key is the URL with lat/lon
  in it, so a move of about a kilometre misses it too. With a copy, Home freezes on an
  old feed instead and says nothing. Home never reads `ApiCache.failureFor`, which
  already classifies a 401 as `LoadFailure.unauthorized`
  (`lib/services/load_state.dart` 77). "Try again" re-sends the same dead token.
- **A dead session also deletes earned XP.** `OfflineVisitQueue.syncNow`
  (`lib/services/offline_visit_queue.dart` 185–209) defers only 5xx and 429. Any other
  status counts as "a real verdict" and the claim is **dropped**. A 401 from
  `require_self` says nothing about the claim, yet it deletes a spot completion the
  traveller earned offline.
- Reinstalling works because `android:allowBackup="false"`: the reinstall wipes
  SharedPreferences, the app starts as a guest, and signing in mints a fresh 30-day token.

The same dead token breaks more than Home. Saved spots, trips, Profile, the bell, push
registration and Explore's signed-in list are all 401 for that account.

## Evidence (collected 2026-10-15, read-only)

**Production telemetry** (`telemetry_events`, kind `api`, non-debug builds). The client
records every failed call with its templated path, status, duration, device, OS and
version.

| Install (prefix) | Device | Last account-scoped 200 | First 401 | Since then |
|---|---|---|---|---|
| `2baac3a9` | Xiaomi M2101K7BI, Android 13, +40 | 2026-10-06 18:05 | **2026-10-07 18:14** | 68 × 401, still failing today |
| `15114ad1` | Xiaomi M2010J19CI, Android 10, +42 | 2026-10-07 15:30 | **2026-10-08 13:51** | 67 × 401, still failing today |
| `cf9b9893` | vivo 1902, Android 9, +42 | 2026-10-04 12:14 | **2026-10-09 15:02** | 10 × 401, last on 10-13 |
| `013dec1b` | Samsung SM-S928B, Android 16, +42 | — | 2026-09-30 11:56 | 148 × 401, then a fresh sign-in at 10-08 19:27 |

- From the first 401 onward, **every** account-scoped path fails on those installs:
  home, progress, ratings, saved-places, itineraries, notifications, login-events,
  push/register and `places?email=`. None of them recovered on its own.
- Requests that don't name the account kept succeeding on the same phones at the same
  time. For example, `15114ad1` got `/api/app/categories` → 200 at 2026-10-15 15:34.
  DNS, TLS and the connection were all fine; the server answered and refused the session.
- **The three phones stuck now all belong to accounts created on 7 September 2026.** Two
  have a first device event at 17:07–17:09. All three first failed between 7 and 9
  October, which is 30 days later. Their `users.token_version` is still **0** and their
  status is **Active**, so nothing revoked them: signing out anywhere would have bumped
  the version.

**Production server** (VM, read-only, 2026-10-15):

- `backend` and `caddy` have been up for 10 days.
- 0 × 5xx and 0 tracebacks in the last 48 h.
- The 401s in the last 48 h are all on account-scoped paths, led by `GET /api/app/home`
  (18).
- `GET /` returns 200 in 0.37 s and a guest `GET /api/app/home` returns 200.
- `GET /api/app/home?email=…` returns `401 {"detail":"Please sign in again to continue"}`,
  both with no token and with a bad one.
- Supabase reports the project as `ACTIVE_HEALTHY`.

**More are due.** By join date, 6 accounts (joined 24, 25 and 28 September) reach day 30
between 24 and 28 October, unless they have signed in again since. Every other
account reaches it 30 days after its last sign-in.

**Ruled out:**

- Corrupt prefs or cache: a cache entry that can't be read is dropped, and the 401s
  come from the server.
- Secure storage: only the passkey and Connect keys live there, and neither is on
  Home's path.
- Wrong API URL: guest calls to the same host succeed.
- DNS/TLS or Android networking: no transport errors on the stuck installs.
- Timeouts and server outage: no 5xx, and the backend has been up for 10 days.
- Revocation: `token_version` is 0.
- A sign-in race: one OnePlus install had 401s on 10-11 and recovered 2 minutes later.

## Approach

**1. Sliding renewal: the backend stays the source of truth, and the app renews while in use.**

- Backend: add `POST /api/auth/refresh`, Bearer-only.
  - A token that `decode_session_token` accepts (signature, `exp`, `tv`) gets a fresh
    30-day token.
  - The new token is minted at the version read from the users row `FOR UPDATE`, per
    the house revocation invariant. If that version no longer matches, or the account
    is missing or Suspended, the answer is 401.
  - The route stays under the `/api/auth/*` per-IP limiter. The app reads a 429 as
    "try later", never as "expired".
- App: on cold start and on resume, read `exp` from the token's own payload (a JWT's
  payload is plain base64 JSON, so no secret is needed).
  - Once less than 23 days remain (the token is a week old), call refresh, at most once
    per 12 h. Store the new token.
  - If this phone's passkey belongs to the same account, re-save it with the new token
    too. The passkey is a copy of the session token and would otherwise die at day 30.
- Outcome: a session ends only after 30 days without opening GoYo, on sign-out
  (everywhere), or on revocation.

**2. When a session is really over, say so and recover without a reinstall.**

- **One signal.** `secure_http`'s `_PinningClient.send` already sees every API response.
  When our own API answers 401 to a request that carried a token (outside
  `/api/auth/*`), it hands that token to a new single-flight `SessionGuard`.
- **The guard confirms before acting.** It does nothing if that token is no longer the
  stored one (a sign-in raced it) or if no one is signed in. Otherwise:
  - If the token's `exp` has passed, the session is over.
  - If not, it asks `/api/auth/refresh`:
    - 200 heals the session, storing the new token.
    - 401 means the session is over.
    - Offline, 429 or 5xx means nothing is known, so it does nothing.
  - One verdict per minute at most.
- **Soft sign-out, not a wipe** (recommended; see the alternatives below).
  - Remove only `session_token` and `user_email`, and remember the email as
    `session_ended_email`.
  - Do what sign-out already does for in-memory and other-device state:
    - drop the Connect keys and close the WebSocket
    - delete this phone's push token at Google, since the server cannot unregister a
      dead session
    - clear the itinerary and progress memory
  - Then `AuthSync.bump()`. The shell restarts in guest mode, so Home loads the guest
    feed and Explore works.
  - **Device-only saved trips (`local_saved_itineraries`), guest data and settings stay.**
  - Home shows one quiet `SoftNotice`, "Your session ended — sign in again to pick up
    where you left off", with a **Sign in** action that opens the Profile tab (the
    sign-in page). The sign-in page shows the same line.
  - Signing in again as the same account resumes everything. A **different** account
    first gets the normal sign-out wipe (`AccountCaches` + `prefs.clear()`), so one
    person's device data is never handed to another.

**3. Home names the real failure.** Home's error card reads `ApiCache.failureFor`:

- **offline** (DNS, refused, timeout): "You're offline", with Try again.
- **server** (5xx, 429, other statuses, TLS): "GoYo isn't answering right now", with
  Try again.
- **unauthorized**: "Please sign in again", with Sign in.

The copy and icons are finalised with the `apple-design` skill. While the card is up,
the 30-second `ForegroundPoller` keeps ticking, so Home recovers by itself when the
connection returns (already true; now covered by a test). Two small fixes on the same
screen:

- `SoftNotice`'s inner `Column` gets `mainAxisSize: MainAxisSize.min`. Inside `Center` it
  stretched to the full screen height, as in the tester's screenshot. Unbounded callers
  are unaffected.
- A cached feed body that won't decode is invalidated and refetched at once, instead of
  wedging Home for the rest of its 2-minute TTL.

**3b. A 401 never deletes a visit claim.** `OfflineVisitQueue` defers a 401 the way it
already defers 5xx and 429, so the claim stays queued. It syncs once the same account
signs in again; a different account gets the sign-out wipe, which empties the queue as
it does today.

**4. Diagnostics that would have found this in minutes.**

- *Client:* `_PinningClient.send` records a readable failure class with each transport
  error: `dns`, `timeout`, `tls`, `refused`, `closed`, `socket`, `other`. It currently
  records `runtimeType`, which release builds obfuscate (`_dIa`, `_pJa`, `_ZIa`: 439,
  150 and 147 production rows that say nothing).
- *Client:* the session guard reports each outcome as telemetry: `session/renewed`,
  `session/renew_failed:<class>`, `session/expired:<local|server>`, plus the token's age
  in whole days and the trigger (`launch`, `resume` or `401`). No token, email or URL is
  included.
- *Backend:* when the ownership guard (or `require_self`) refuses a request that did
  carry a token, log one line with the path template and the reason:
  `expired Nd ago`, `revoked`, `invalid` or `other account`. Never the token or the
  email.

**Alternatives rejected**

- Lengthen the token to 90–180 days: this moves the cliff, does nothing for sessions
  already dead, and widens what a stolen token is worth.
- Stay signed in and show an in-place re-sign-in prompt: more seamless, but it needs new
  sign-in UI on Home plus handling for a different Google account. A soft sign-out
  reuses the guest mode and sign-in page that already exist.
- Clear prefs on any 401: this destroys device-only trips (the very loss reinstalling
  causes), and transient 401s during sign-in races would sign people out.
- Accept expired tokens for a grace period server-side, so old builds limp on: this
  weakens auth to paper over a client gap.
- Generic retries with backoff in `ApiCache`: the evidence shows no transport failures
  on the stuck installs. Home already falls back to its cached copy, and the poller
  already retries every 30 s. Blind retries would multiply load during an outage and
  add nothing here.

## Scope

**In scope:**

- the refresh route and its tests
- the backend 401-reason log line
- the app pieces: renewal, `SessionGuard` and the 401 hook, soft sign-out, Home's
  three-way error card, `SoftNotice` sizing, corrupt-feed recovery, readable transport
  error classes and session telemetry
- the Flutter tests listed below

**Out of scope:**

- per-device sessions ("option D" in the server-logout design)
- an absolute session cap: there is none today, and revocation covers theft
- other screens' error copy beyond Home (Profile, Saved and Connect already have their
  own 401 handling or fall to guest once the soft sign-out lands)
- generic retries
- certificate pinning
- iOS-specific work

## Touched surfaces

- **backend:**
  - `main.py`: the refresh route beside logout (~2507); a rejection-reason helper used
    by `OwnershipGuardMiddleware` (~529) and `require_self` (~1561)
  - new `test_session_refresh.py`, added to `.github/workflows/ci-backend.yml`
- **flutter_app:**
  - new `lib/services/session_guard.dart`
  - `lib/services/secure_http.dart`: the 401 hook and transport error class
  - `lib/services/telemetry_service.dart`: session events
  - `lib/main.dart`: renew on launch and resume; listen for session end
  - `lib/login_page.dart`: the different-account wipe and the notice
  - `lib/home_page.dart`: the three-way card, the session notice and the corrupt-body
    drop
  - `lib/widgets/soft.dart`: `SoftNotice` sizing
  - tests under `test/`
- admin_dashboard and the website are untouched.

## Data & API changes

- `POST /api/auth/refresh`:
  - **Request:** `Authorization: Bearer <token>`, no body.
  - **200:** `{"token": "<jwt>"}`, with the same `sub`, `tv` = the row's current
    version, and `exp` = now + 30 d.
  - **401:** `{"detail": "Please sign in again to continue"}`.
  - **429:** from the limiter.
- No new columns or tables, and no migration.
- New prefs keys: `session_ended_email` and `session_renew_attempt_at` (epoch ms).
- Telemetry uses existing kinds (`signin` for session outcomes, `metric` for the renewal
  round trip), so ingest is unchanged.

## Tests

- **Backend (pytest):**
  - refresh with a valid token gives a later `exp` and the same `tv`, and the new token
    passes the ownership guard
  - an expired token gives 401
  - a revoked token (`tv` bumped) gives 401, even within the 30 s version cache
  - a Suspended account gives 401; a missing account gives 401
  - no bearer gives 401; a signup ticket gives 401
  - logout after a refresh kills the refreshed token
  - 429 from the limiter
- **Flutter (`flutter test`):**
  - session guard: not due means no call; due plus 200 stores the token and re-saves the
    passkey; 401 ends the session; offline, DNS, TLS, timeout, 429 and 5xx change
    nothing; a stale token (a race) is ignored; single-flight; guests are ignored; a
    malformed token makes it ask the server
  - secure_http: a 401 with a token reaches the guard; a 401 without one, or on
    `/api/auth/*`, does not
  - Home: `SocketException` with "Failed host lookup", `HandshakeException` and
    `TimeoutException` show the offline or server card; 401/403 show the sign-in card;
    429/500/502/503/504 show the server card
  - Home: Try again re-fetches; a poll tick after a failure recovers (restoration); a
    corrupt cached body recovers; startup paints the cached feed
  - soft sign-out keeps local trips, guest data and settings, drops the token and email,
    and bumps `AuthSync`; a different account signing in afterwards gets the wipe
  - `SoftNotice` inside `Center` is no taller than its content
- **Device:**
  - emulator against a local backend: inject an expired token into a debug build's
    prefs via `run-as` and confirm Home → guest feed + notice → sign in → back to the
    same data
  - airplane mode → offline card → back online → recovers within one poll
  - backend down → server card
  - the same checks on the OnePlus once +43 is on it

## Rollout

1. **Backend first** (push, then pull on the VM). The refresh route is unused by +40/+42,
   so nothing changes for them.
2. Then **1.0.0+43**. Only that build fixes phones. Ship it before 24 October, when the
   next accounts reach day 30.
3. **Now, before any build:** tell the three stuck testers to use **Profile → Log out →
   sign in again**. It works with a dead token (log-out never waits on the network). Like
   reinstalling, it loses trips saved only on the device; the +43 soft sign-out is what
   stops that.

## Risks & unknowns

- **Sliding sessions extend a stolen token.** It can now be renewed until a sign-out or
  revocation, instead of dying at day 30. This is accepted because sign-out signs out
  everywhere and bumps `token_version`. An absolute cap (an `auth_time` claim) is the
  follow-up if wanted.
- **Not all 401s should end a session.** `places/{id}/visit` and some Connect routes may
  401 for a reason unrelated to the token. The guard's confirm-by-refresh step is what
  keeps those from signing anyone out, and tests pin it.
- **Clock skew.** The local `exp` check uses the phone's clock. It never ends a session
  by itself: a session ends only after the server has refused the token. A 401 plus a
  past `exp` skips the confirming round trip; at launch, a past `exp` just asks the
  server, so a phone whose clock is ahead keeps its live session.
- **The Samsung `013dec1b` timeline** (401s from 30 September, account joined
  17 August) fits a sign-in on about 31 August, but no event proves that sign-in. The
  other three are exact.
- The emulator needs Google sign-in to work against a local backend to verify the full
  re-sign-in loop. If it doesn't, the loop is verified up to the sign-in page, plus on
  the OnePlus after +43.
