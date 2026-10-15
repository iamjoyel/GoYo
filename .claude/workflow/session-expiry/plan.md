# Session expiry — plan

Branch `feat/session-expiry`, worktree `.worktrees/session-expiry` (from `main` @ `9336665`).
Design: `design.md` (approved 2026-10-15: sliding renewal + soft sign-out).

## Baseline (phase 2, 2026-10-15, before any change)

| Component | Command | Result |
|---|---|---|
| backend | `python -m py_compile main.py` | OK |
| backend | CI list from `.github/workflows/ci-backend.yml` (run from `backend/`) | **907 passed, 8 skipped** (1618 deprecation warnings, pre-existing) |
| flutter_app | `flutter analyze --no-fatal-infos` | No issues found |
| flutter_app | `flutter test` | **All 1019 tests passed** |

`flutter pub get` dirtied the four generated plugin files (line endings only). They are
**never staged**: `git checkout -- flutter_app/linux flutter_app/macos` before each commit.

Conventions for every task:

- Surgical diffs. Never `dart format` an existing file.
- Comments record *why* (house rule 6).
- Run backend tests from `backend/` with
  `"/o/GoYo App/backend/venv/Scripts/python.exe" -m pytest`.
- Each red→green cycle is one commit, `<type>(<scope>): …`, ending with the
  Co-Authored-By trailer.
- UI tasks invoke `anthropic-skills:apple-design` first.

---

## Backend

### Task B1 — RED: the refresh route's contract
- **Files:** new `backend/test_session_refresh.py`
- **Change:** set up the module exactly like `test_auth_hardening.py` lines 20–98:
  scratch SQLite, R2 vars blanked, `_clear_limiters` autouse, `teardown_module`, and
  `_register`, `_token` and `_auth` helpers. `_short(token, exp)` re-signs the claims
  with a given `exp` using `main.JWT_SECRET_KEY`. Tests:
  1. `test_a_live_token_is_traded_for_a_fresh_30_days`:
     - register, login, then shorten the token to an hour
     - `POST /api/auth/refresh` with it returns 200 and `token`
     - decoded: same `sub`, `tv` = the row's version, and `exp ≥ now + 29.9 d`
     - `GET /api/app/user/{email}` with the new token returns 200
  2. `test_an_expired_token_is_not_renewed`: `exp` = now − 3 days gives 401 with
     `detail == "Please sign in again to continue"`.
  3. `test_a_revoked_token_is_not_renewed_even_inside_the_version_cache`: warm the cache
     with a GET, bump `token_version` on the row directly (as
     `test_reissue_does_not_trust_a_stale_version_cache` does), then refresh gives 401.
  4. `test_a_suspended_account_is_not_renewed`: set `status='Suspended'` directly (no
     bump), then 401.
  5. `test_nothing_but_a_live_session_is_renewed`: these all give 401:
     - no header
     - `Bearer garbage`
     - a `main.create_signup_ticket(...)`
     - a well-signed token for `ghost@example.com`, an account that does not exist
  6. `test_logout_kills_a_renewed_token`: refresh, then logout with the *renewed*
     token, then clear `_TOKEN_VERSIONS`; the original and the renewed token both
     give 401 on `/api/app/user/{email}`.
  7. `test_refresh_sits_behind_the_sign_in_limiter`: fill `_AUTH_LIMIT` with bad
     logins, then refresh with a live token gives 429. The app reads that as "later",
     never as "expired".
- **Verify:** `pytest test_session_refresh.py -q` fails: 404s, and 405s for the route.
- **Done when:** every test fails for the missing route and none for a setup error.

### Task B2 — GREEN: `POST /api/auth/refresh`
- **Files:** `backend/main.py`, a new route directly after `logout` (~2569, before
  `class AdminEmailSchema`)
- **Change:**
  ```python
  @app.post("/api/auth/refresh")
  def refresh_session(request: Request, db: Session = Depends(get_db)):
      """Trade a live session token for one with a fresh 30 days.
      <why: 2026-10-07..09, three testers who joined on 7 Sep found every
      account screen refusing them and Home calling it a connection problem;
      nothing could renew a token, so only a reinstall got them back in. The
      app now swaps a token once it is a week old. Only a live one: expired,
      revoked (row version, read FOR UPDATE, never the 30 s cache -- same
      invariant as logout's re-issue), Suspended or unknown is 401. Unlike
      logout, NOT exempt from the /api/auth limiter: a 429 costs nothing,
      the app keeps the token it has and tries later.>"""
      invalid = HTTPException(status_code=401,
                              detail="Please sign in again to continue")
      if not bearer_email(request):
          raise invalid
      raw = request.headers.get("authorization", "")[7:].strip()
      try:
          claims = jwt.decode(raw, JWT_SECRET_KEY, algorithms=[JWT_ALGORITHM])
      except jwt.PyJWTError:
          raise invalid
      # The token's own `sub`: it was minted from users.email as stored.
      user = (db.query(User).filter(User.email == claims.get("sub"))
              .with_for_update().first())
      if (user is None or user.status == "Suspended"
              or int(claims.get("tv", 0) or 0) != int(user.token_version or 0)):
          raise invalid
      token = create_session_token(user.email, int(user.token_version or 0))
      db.commit()          # releases the row lock; nothing was written
      return {"token": token}
  ```
- **Verify:** `pytest test_session_refresh.py -q` gives 7 passed, and
  `python -m py_compile main.py` is OK.
- **Done when:** B1 is green. Commit `feat(backend): a live session token can be renewed`.

### Task B3 — RED → GREEN: say why a token was refused
- **Files:** `backend/main.py`: a helper above `bearer_email` (~1550), called from
  `OwnershipGuardMiddleware.dispatch` (~530) and `require_self` (~1569); tests appended
  to `backend/test_session_refresh.py`
- **RED:** `test_a_refused_token_is_logged_with_its_reason_and_nothing_else` (pytest
  `caplog` at WARNING on logger `"goyo"`). Clear `main._REJECTION_LOGGED` first.
  - An expired token (3 days) on `GET /api/app/users/{email}/progress` logs one line
    containing `/api/app/users/{email}/progress` and `expired 3d ago`.
  - The line contains neither the email nor the token.
  - A bumped `tv` logs `revoked`.
  - A live token for B naming A logs `other account`.
  - Repeating the expired request at once logs nothing new (throttled).
- **GREEN:**
  ```python
  _REJECTION_LOGGED: dict = {}     # (path, reason) -> last logged, epoch s
  def _log_session_refusal(request: Request) -> None:
      """<why: 30-day expiry stayed invisible server-side for days -- the
      only trace was client telemetry. One line per path and reason a
      minute; the path is templated and neither the token nor the address
      is ever written.>"""
      authz = request.headers.get("authorization", "")
      reason = "no token"
      if authz.lower().startswith("bearer "):
          try:
              c = jwt.decode(authz[7:].strip(), JWT_SECRET_KEY,
                             algorithms=[JWT_ALGORITHM],
                             options={"verify_exp": False})
              exp = c.get("exp")
              if c.get("typ") == "signup":
                  reason = "signup ticket"
              elif exp is not None and exp < time.time():
                  reason = f"expired {int((time.time() - exp) // 86400)}d ago"
              elif (_current_token_version(c.get("sub") or "") >= 0
                    and int(c.get("tv", 0) or 0)
                    != _current_token_version(c.get("sub") or "")):
                  reason = "revoked"
              else:
                  reason = "other account"
          except jwt.PyJWTError:
              reason = "invalid"
      path = "/".join("{email}" if ("@" in s or "%40" in s.lower()) else s
                      for s in request.url.path.split("/"))
      now = time.time()
      if now - _REJECTION_LOGGED.get((path, reason), 0) < 60:
          return
      if len(_REJECTION_LOGGED) > 1000:
          _REJECTION_LOGGED.clear()
      _REJECTION_LOGGED[(path, reason)] = now
      log.warning("[auth] 401 %s: %s", path, reason)
  ```
  (Read `_current_token_version` once into a local; the snippet calls it twice only
  for brevity.) Call it in `OwnershipGuardMiddleware` right before its 401
  `JSONResponse`, and in `require_self` right before it raises. `log.warning` because
  the `goyo` logger has no handler and Python's last-resort handler prints WARNING and
  above (`log.info` lines never reach `docker compose logs`).
- **Verify:** `pytest test_session_refresh.py test_auth_hardening.py test_app_security.py -q`
  all pass.
- **Done when:** green. Commit `feat(backend): a refused session says why in the log`.

### Task B4 — CI runs the new file
- **Files:** `.github/workflows/ci-backend.yml` line 53: add `test_session_refresh.py`
  after `test_auth_hardening.py`.
- **Verify:** run the full CI list from `backend/`. Expect **907 + new passed, 8 skipped**.
- **Done when:** green. Commit `ci(backend): run the session refresh tests`.

---

## Flutter app

### Task F1 — RED → GREEN: readable transport failures
- **Files:** `flutter_app/lib/services/load_state.dart` (append);
  `flutter_app/test/load_state_test.dart` (new group)
- **RED** (`group('transportFailureName')`):

  | Input | Expected |
  |---|---|
  | `SocketException('Failed host lookup: …')` | `dns` |
  | `http.ClientException('SocketException: Failed host lookup: …')` | `dns` |
  | `TimeoutException('x')` | `timeout` |
  | `HandshakeException('x')` | `tls` |
  | `SocketException('Connection refused')` | `refused` |
  | `http.ClientException('Connection closed before full header was received')` | `closed` |
  | `SocketException('Network is unreachable')` | `socket` |
  | `StateError('x')` | `other` |
- **GREEN:**
  ```dart
  /// A readable name for a request that never got an answer, for telemetry.
  /// <why: runtimeType is obfuscated in release builds -- production's
  /// failed calls read `_dIa`, `_pJa`, `_ZIa` (736 rows that say nothing).
  /// The message text is not obfuscated, so match on that.>
  String transportFailureName(Object error) {
    final text = error.toString();
    if (text.contains('Failed host lookup')) return 'dns';
    if (error is TimeoutException || text.contains('TimeoutException')) {
      return 'timeout';
    }
    if (error is TlsException || text.contains('HandshakeException')) return 'tls';
    if (text.contains('Connection refused')) return 'refused';
    if (text.contains('Connection closed') ||
        text.contains('Connection reset')) {
      return 'closed';
    }
    if (error is SocketException || text.contains('SocketException')) {
      return 'socket';
    }
    return 'other';
  }
  ```
- **Verify:** `flutter test test/load_state_test.dart`.
- **Done when:** green. Commit `feat(flutter): a failed request names its cause in readable words`.

### Task F2 — RED → GREEN: secure_http records it and reports refused sessions
- **Files:** `flutter_app/lib/services/secure_http.dart` (`_PinningClient.send`
  110–141; new top-level hook + function); new `flutter_app/test/secure_http_session_test.dart`
- **RED:** tests on the new top-level `reportRejectedSession(Uri url, int status, String? token)`:
  - 401 + token on `${ApiConfig.baseUrl}/api/app/home` calls `onSessionRejected` with
    that token.
  - These do not call it:
    - 401 with a null or empty token
    - 401 on `/api/auth/refresh` or `/api/auth/logout`
    - 403, 429 or 500
    - 401 from another host (`https://nominatim.openstreetmap.org/…`)
  - A source guard: `send()` passes `transportFailureName(e)` as `error:`, not
    `runtimeType`.
- **GREEN:**
  ```dart
  /// Told when our own API refuses a session token. <why: the app reads
  /// "signed in" as user_email being set and never looked at the token, so a
  /// dead one left every account screen failing for good. SessionGuard sets
  /// this; secure_http only reports, it does not decide.>
  void Function(String token)? onSessionRejected;

  @visibleForTesting
  void reportRejectedSession(Uri url, int status, String? token) {
    if (status != 401 || token == null || token.isEmpty) return;
    if (url.host != _PinningClient._apiHost) return;
    // Its own verdicts: refresh 401 is how SessionGuard learns the answer,
    // and logout of a dead token is already the end.
    if (url.path.startsWith('/api/auth/')) return;
    onSessionRejected?.call(token);
  }
  ```
  In `send()`, capture the token in use (the one attached, or the bearer of an
  explicit `Authorization` header). After `_inner.send` and `recordApiCall`, call
  `reportRejectedSession(request.url, response.statusCode, used)`. In the `catch`,
  replace `e.runtimeType.toString()` with `transportFailureName(e)` (import
  `load_state.dart`).
- **Verify:** `flutter test test/secure_http_session_test.dart test/telemetry_redaction_test.dart`.
- **Done when:** green. Commit `feat(flutter): a refused session token is reported to one place`.

### Task F3 — RED → GREEN: SessionGuard reads its own token
- **Files:** new `flutter_app/lib/services/session_guard.dart`; new
  `flutter_app/test/session_guard_test.dart`
- **RED:**
  - `readSessionClaims(token)` on a JWT built in the test (base64url header, payload
    `{"sub":"Ada@Example.com","tv":2,"exp":<epoch>}`, any signature) returns `sub`,
    `tv` and `expires` (UTC).
  - It returns null for: `''`, `'a.b'`, `'a.!!!.c'`, a payload that isn't JSON, and a
    payload with no `exp`.
- **GREEN:** `class SessionClaims { final String sub; final int tv; final DateTime expires; }`
  and `SessionClaims? readSessionClaims(String token)`:
  - split on `.`, needing exactly 3 parts
  - `base64Url.normalize` the payload, then `utf8.decode` and `jsonDecode`
  - `exp` as num, multiplied by 1000 into a UTC `DateTime`
  - `try/catch` returns null

  The doc comment says the signature is NOT checked (the server's job), and that this
  only reads when the token says it ends.
- **Verify:** `flutter test test/session_guard_test.dart`.
- **Done when:** green. Commit `feat(flutter): the app can read when its session token ends`.

### Task F4 — RED → GREEN: renewal on launch and resume
- **Files:** `session_guard.dart`, `session_guard_test.dart`
- **RED** (a `MockClient` for `client`, a fixed clock `now`, prefs mocks,
  `FlutterSecureStorage.setMockInitialValues`). `renewIfDue(trigger:)`:
  - Guest (no `user_email`): no request.
  - Token with 25 d left: no request.
  - Token with 20 d left: one `POST /api/auth/refresh` with `Authorization: Bearer <that token>`.
    - 200 `{"token":"NEW"}`: prefs `session_token == NEW`.
    - A passkey for the same email: it is re-saved with `NEW`.
    - A passkey for another email: untouched.
  - The same again within 12 h: no second request. The attempt is stamped in
    `session_renew_attempt_at`.
  - 401: `_end` runs (asserted via F6's effects: token and email gone, marker set). Until
    F6 lands, assert `onSessionEnded` was called.
  - 429, 500, 503, `SocketException`, `TimeoutException`: the token is unchanged and the
    session not ended.
  - The token was replaced during the request (a sign-in raced it): `NEW` is NOT written.
  - The local `exp` has passed: it still asks the server (clock-skew rule); a 200 renews.
  - A malformed token: it asks the server.
  - `user_email` set with no `session_token`: it ends with reason `missing`, no request.
  - `sub` ≠ `user_email` (case-insensitive): it ends with reason `mismatch`, no request.
- **GREEN:**
  - constants `renewWhenLeft = Duration(days: 23)` and
    `renewAttemptEvery = Duration(hours: 12)`
  - `@visibleForTesting late http.Client client = http.pinnedClient;`
  - `@visibleForTesting DateTime Function() now = DateTime.now;`
  - `Future<void> renewIfDue({required String trigger})`
  - `Future<int?> _refresh(String token, String email, String trigger)`, which returns
    the status (null when no answer) and writes the new token only if prefs still hold
    `token` and `email`
  - a renewal records `TelemetryService.instance.recordMetric('session_renewed', ms)`
- **Verify:** `flutter test test/session_guard_test.dart`.
- **Done when:** green. Commit `feat(flutter): a session renews itself while the app is used`.

### Task F5 — RED → GREEN: confirm a refused session before acting
- **Files:** `session_guard.dart`, `session_guard_test.dart`
- **RED:** `reportUnauthorized(token)`, awaited via a test-visible `pending` future:
  - Guest: nothing.
  - `token` ≠ the stored token (a race): no request, nothing ends.
  - Stored token with a past `exp`: ends (`expired_local`) with no request.
  - Live-looking token, refresh 200: the token is replaced and nothing ends.
  - Refresh 401: ends (`server`).
  - Refresh 429, 5xx or offline: nothing ends.
  - Five reports at once give one request (single flight).
  - Another report within 60 s of a server check gives no request.
- **GREEN:**
  - `void reportUnauthorized(String token)` (single flight via `Future<void>? _verifying`)
  - `DateTime? _lastServerCheck`; `start()` sets `http.onSessionRejected = reportUnauthorized`
  - `@visibleForTesting Future<void>? get pending`
  - `@visibleForTesting void resetForTest()`
- **Verify:** `flutter test test/session_guard_test.dart`.
- **Done when:** green. Commit `feat(flutter): a refused token is confirmed with the server before the session ends`.

### Task F6 — RED → GREEN: the soft sign-out, and settling it at the next sign-in
- **Files:** `session_guard.dart`, `session_guard_test.dart`,
  `flutter_app/lib/services/telemetry_service.dart` (one method)
- **RED:**
  - Ending removes exactly `session_token`, `user_email`, `user_name`, `first_name`,
    `profile_image_url` and `session_renew_attempt_at`, and sets
    `session_ended_email = <email>`.
  - It keeps:
    - `local_saved_itineraries`
    - the guest-store keys (`guest_saved_places`, `guest_itinerary_history`; confirm
      the exact names in `guest_store.dart` while doing this task)
    - `api_cache:home:<email>`, `theme_mode`, `dismissed_update_id`
    - the passkey
    - `offline_visit_queue`
  - It calls `onSessionEnded(email)` **before** prefs change, and `AuthSync.instance`
    notifies **after**.
  - It records one telemetry event `signin` `session/ended` whose message is
    `reason=<r> trigger=<t> age_days=<n>`, with no email and no token.
  - If `user_email` changed meanwhile (someone signed in), it does nothing.
  - `settleEndedSession(email)`:
    - same email: only the marker is removed
    - different email: `prefs.clear()` via `AccountCaches.clearBeforeWipe/AfterWipe`,
      with this device's passkey re-saved as `_logOut` does
    - no marker: nothing
- **GREEN:**
  - `Future<void> _end(String email, String reason, String trigger, SessionClaims? c)`
  - `static const endedEmailKey = 'session_ended_email'`
  - `static Future<void> settleEndedSession(String email)`
  - in telemetry: `void recordSessionEnded(String reason, String trigger, int? ageDays)`,
    `kind: 'signin'`, name `session/ended`, shown in admin's sign-in failures by design
  - after the removals, `SavedSpotsStore.instance.clear()` (mirrors `clearAfterWipe`, so
    the store drops the account's set and the guest view shows guest saves)
- **Verify:** `flutter test test/session_guard_test.dart test/passkey_store_test.dart`.
- **Done when:** green. Commit `feat(flutter): a dead session signs out softly, keeping what the phone holds`.

### Task F7 — RED → GREEN: a 401 never deletes a visit claim
- **Files:** `flutter_app/lib/services/offline_visit_queue.dart` 170, 191; add a
  `@visibleForTesting` `post` seam beside the others (`= http.post`);
  `flutter_app/test/offline_visit_queue_test.dart` (new tests)
- **RED:** queue one claim, then make `post` answer:
  - 401: the claim is still queued and its local "completed" mark is kept.
  - 422: the claim is dropped (an existing verdict, unchanged).
  - 200: the claim is synced.
- **GREEN:** `} else if (res.statusCode >= 500 || res.statusCode == 429 || res.statusCode == 401) {`
  with a comment: a refused session says nothing about the claim, the claim waits for
  the same account to sign in again, and a different account's sign-in empties the
  queue via the wipe.
- **Verify:** `flutter test test/offline_visit_queue_test.dart`.
- **Done when:** green. Commit `fix(flutter): a refused session no longer throws away an earned visit`.

### Task F8 — SoftNotice is as tall as what it says (apple-design first)
- **Files:** `flutter_app/lib/widgets/soft.dart` ~2038 (the inner `Column` of
  `SoftNotice.build`); `flutter_app/test/soft_components_test.dart`
- **RED:** pump a `SoftNotice.error(title:, message:, action:)` inside
  `Center` in a 412×900 view. Its rendered height is under 300 (today it is the full
  900).
- **GREEN:** `mainAxisSize: MainAxisSize.min` on that `Column`, with a one-line comment
  (inside a `Center` it stretched to the full screen; see the tester's screenshot).
- **Verify:** `flutter test test/soft_components_test.dart test/soft_gallery_test.dart test/design_tokens_test.dart`.
- **Done when:** green. Commit `fix(flutter): a notice is as tall as what it says`.

### Task F9 — Home names the failure (apple-design first)
- **Files:** `flutter_app/lib/home_page.dart`:
  - new `LoadFailure? _failure` state
  - set in `fetchData` 425–439 from
    `ApiCache.instance.failureFor(uri, cacheKey: 'home:$email')`, falling back to
    `LoadFailure.server` in the `catch`
  - error UI 676–701

  New `flutter_app/test/home_error_state_test.dart`, reusing `home_cold_start_test`'s
  harness: `_FakeGeolocator`, `cache.fetcher`, and `SharedPreferences` without a cached
  feed.
- **RED:**

  | `fetcher` | Card shows | Icon | Action |
  |---|---|---|---|
  | throws `SocketException('Failed host lookup')` | "You're offline" + `LoadOutcome.offline` message | `wifi_off_rounded` | **Try again** |
  | throws `TimeoutException` | the offline card | | |
  | throws `HandshakeException` | "GoYo isn't answering right now" | `cloud_off_rounded` | **Try again** |
  | 500, 502, 503, 504 or 429 | the server card | | |
  | 401 or 403 | "Please sign in again" (`LoadOutcome.unauthorized` message) | `lock_outline_rounded` | **Sign in** |

  - **Try again** issues another `/api/app/home` request.
  - **Restoration:** after the offline card, the fetcher answers 200 with a feed and
    `fetchData()` re-runs (call through `tester.state`, as the poll tick does). The card
    is gone and the feed is painted.
  - **Startup:** 200 at once means no card.
  - No card ever reads "We couldn't reach GoYo".
- **GREEN:**
  - `_failure` decides title, message, icon and action; copy comes from
    `LoadOutcome(...).message`, so no new strings for the bodies.
  - The unauthorized action calls `SessionGuard.instance.endNow(trigger: 'home')`,
    which F6 exposes: the user asked to sign in, so the session is let go softly (no
    wipe) and the shell is asked to open the sign-in tab (F11).
- **Verify:** `flutter test test/home_error_state_test.dart test/home_cold_start_test.dart test/home_layout_test.dart test/design_tokens_test.dart`.
- **Done when:** green. Commit `feat(flutter): Home says whether it is offline, the server, or the session`.

### Task F10 — Home: corrupt cached feed + session-ended notice (apple-design first)
- **Files:** `home_page.dart` (`fetchData`, `build` top section); `home_error_state_test.dart`
- **RED:**
  1. Corrupt cache: prefs hold `api_cache:home:<email>` with a fresh stamp and body
     `"{not json"`, and the network answers 200 with a good feed. Home paints the good
     feed, not an error, and the bad entry is gone from prefs.
  2. Guest Home with `session_ended_email` set shows a `SoftNotice.info` reading "Your
     session ended. Sign in again to pick up where you left off." **Sign in** calls
     `onOpenProfile`. Without the marker there is no notice.
- **GREEN:**
  1. In `fetchData`, wrap the network-path `_applyHome(body)`. On
     `FormatException`/`TypeError`, `await ApiCache.instance.invalidate('home:$email')`,
     then make one `ApiCache.instance.get(..., force: true)` and apply that, or fall
     into the error path.
  2. Read `session_ended_email` in `fetchData` (it already loads prefs) into
     `_sessionEnded`, and render the notice above `_buildTop`'s section.
- **Verify:** as F9.
- **Done when:** green. Commit `feat(flutter): Home recovers from a bad saved feed and says when a session ended`.

### Task F11 — Wire the guard into the shell
- **Files:** `flutter_app/lib/main.dart`:
  - `initState` ~227:
    `SessionGuard.instance.start(onSessionEnded: _releaseSession)`
  - `_checkAuth` ~328: `unawaited(SessionGuard.instance.renewIfDue(trigger: 'launch'))`
    inside `if (_isAuthenticated)`
  - new `_releaseSession(String email)` beside `_logOut`
  - `_onAuthChanged` ~290 opens tab 3 when `SessionGuard.instance.takeSignInRequest()`
    is true

  The guard registers an `AppLifecycleListener(onResume: () => renewIfDue(trigger: 'resume'))`
  in `start()`.

  New `flutter_app/test/session_wiring_test.dart`: source guards in the style of
  `home_poll_wiring_test.dart`.
- **`_releaseSession`** does `_logOut`'s in-memory half:
  - `ItineraryGlobalState.instance.clear()`
  - `ProgressSync.instance.clear()`
  - Connect keys forgotten and bound to null
  - `ConnectService.instance.disconnect()`
  - `PushService.instance.signOut()` (deletes the FCM token at Google; the dead session
    cannot unregister)
  - `ProximityAlertService.instance.syncWithPlan()`
  - `ApiCache.instance.clearMemory()`
  - `popUntil(isFirst)`
  - **no** `prefs.clear()` and **no** `AuthSync.bump()` (the guard does both halves in
    order)
- **RED → GREEN** (source guards):
  - `main.dart` starts the guard in `initState`.
  - `_checkAuth` calls `renewIfDue(` only inside `if (_isAuthenticated)`.
  - `_releaseSession` contains `PushService.instance.signOut()` and
    `ConnectService.instance.disconnect()`, and does NOT contain `prefs.clear()`.
  - `route_rebuild_test.dart` still passes (no second `MainScreen`).
- **Verify:** `flutter test test/session_wiring_test.dart test/route_rebuild_test.dart test/home_poll_wiring_test.dart`.
- **Done when:** green. Commit `feat(flutter): the shell lets a dead session go and renews a live one`.

### Task F12 — Sign-in settles an ended session, and says so (apple-design first)
- **Files:** `flutter_app/lib/login_page.dart`:
  - `_completeOAuthSignIn` ~93: after `pendingRevocation`, call
    `await SessionGuard.settleEndedSession(result.email)`
  - `_completePasskeySignIn` ~214: the same with `_passkeyEmail`, before reading the
    record
  - `initState` reads `SessionGuard.endedEmailKey` into `_sessionEnded`
  - the panel shows a `SoftNotice.info` above "Sign in or create an account" when set

  `flutter_app/test/session_guard_test.dart` (settle cases are already in F6); new
  widget test in `flutter_app/test/login_session_notice_test.dart`.
- **RED:** LoginPage with the marker shows the notice. Without it there is none.
- **Verify:** `flutter test test/login_session_notice_test.dart test/design_tokens_test.dart`.
- **Done when:** green. Commit `feat(flutter): signing in again after a session ended picks up where it left off`.

### Task F13 — Full suites + analyze
- **Verify:**
  - `flutter analyze --no-fatal-infos` gives no issues.
  - `flutter test` gives 1019 + new, all passed.
  - The backend CI list gives 907 + new passed, 8 skipped.
- **Done when:** all green, compared against the baseline above.

---

## Runtime verification (phase 4 end, before review)

Emulator, debug build, local backend (`backend-local-sqlite`):

1. Sign in, or seed a session via `run-as` prefs. Replace `session_token` with one
   signed by the dev secret with `exp` = now − 1 day.
2. Cold start. Expected:
   - Home flips to the guest feed with the "Your session ended" notice
   - the visit queue is intact and local trips are still listed
   - telemetry carries `session/ended reason=expired_local`
   - the backend log shows `[auth] 401 /api/app/home: expired 1d ago`
3. Tap **Sign in**, which opens the sign-in page with its notice. If Google sign-in
   works against the local backend, sign in as the same account and everything returns.
   If not, record that and verify on the OnePlus after +43.
4. Token with 20 d left, then resume: one `/api/auth/refresh` in the backend log, and
   the new token in prefs.
5. Airplane mode on a fresh install: offline card. Back online: recovered within one
   poll.
6. Backend stopped: server card.

## Finish (phase 7)

- `pubspec.yaml` → `1.0.0+43`.
- `CODEBASE_MAP.md`:
  - §2 auth routes: `/api/auth/refresh`
  - `services/session_guard.dart` in §3
  - the gotcha "a 401 ends a session only after SessionGuard confirms it"
  - refresh the stale §2 line anchors
- `review.md` from `/code-review high` (auth-touching, so phase 6 is mandatory).
- Memory: update `goyo-session-revocation`.
