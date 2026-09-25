# Server-side sign-out — plan

Phase 3 artifact · slug `server-logout` · 2026-09-25 · design: `design.md` (option C approved)

Worktree: `O:\GoYo App\.claude\worktrees\cranky-pike-470859`, branch `claude/cranky-pike-470859`,
fast-forwarded to `main` @ `caa23f2`. This is the app-made worktree for this session, inside the
repo, so no second `.worktrees/` checkout was created.

## Baseline (phase 2, before any change)

| Component | Command | Result |
|---|---|---|
| backend | `python -m py_compile main.py` | OK |
| backend | CI list (`ci-backend.yml:53`) | **722 passed, 7 skipped**, 210 warnings (pre-existing deprecations) |
| flutter | `flutter analyze --no-fatal-infos` | No issues found |
| flutter | `flutter test` | **608 passed**, All tests passed |

## Conventions for every task

- Surgical diffs. Never run `dart format` or any other formatter on an existing file. Match the
  surrounding indentation and comment density by hand.
- Comments record *why*. Follow the house style in `auth_service.dart` / `main.dart` / `main.py`,
  where docstrings say what broke and why the alternative was rejected.
- Do not write source through PowerShell `Set-Content` (mojibake/BOM). Use the Edit tool.
- Commit messages go through `git commit -F <file>` and end with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

---

## Backend

### Task 1 — Red: backend tests for logout re-issue
- **Files:** `backend/test_auth_hardening.py`. Append after
  `test_logout_without_a_token_is_still_a_clean_200` (end of the "a session token can be taken back"
  block).
- **Change:** add `import jwt` next to the existing imports if it is not already there. Add four
  tests:
  1. `test_logout_can_reissue_the_passkeys_token`: register `keeper@example.com`, take a token, and
     POST `/api/auth/logout` with `json={"reissue": True}`. Expect 200 and a `token` that differs
     from the old one. Then `main._TOKEN_VERSIONS.clear()`: the old token gets 401 on
     `/api/app/user/keeper@example.com` and the new one gets 200.
  2. `test_a_reissued_token_never_outlives_the_one_presented`: register, take a token, read its
     `tv` with `jwt.decode(t, options={"verify_signature": False})`, then build a token with the
     same `sub`/`tv` and `exp = int(time.time()) + 3600` via
     `jwt.encode(..., main.JWT_SECRET_KEY, algorithm=main.JWT_ALGORITHM)`. Log out with it and
     `reissue`. The re-issued token's `exp` must equal the crafted `exp`.
  3. `test_a_plain_logout_hands_back_no_token`: log out with a token, once with no body and once
     with `json={"reissue": False}`. Both give 200 with no `"token"` key. This is a guard that stays
     green on the old code.
  4. `test_reissue_needs_a_live_session`: `reissue` with no header gives 200 and no token. Log out a
     token, clear the cache, then send `reissue` with the same (now dead) token: 200 and no token.
     Also a guard.
- **Verify:** `cd backend && python -m pytest test_auth_hardening.py -q -p no:cacheprovider`
- **Done when:** tests 1 and 2 FAIL (no `token` in the response) and 3 and 4 pass. Paste the failure.

### Task 2 — Green: logout re-issues at the presented expiry
- **Files:** `backend/main.py`: `create_session_token` (~L1617) and `logout` (~L2406).
- **Change:**
  - `def create_session_token(email: str, token_version: int = 0, expires=None) -> str:` becomes
    `"exp": expires if expires is not None else datetime.utcnow() + timedelta(days=30)`. Add a
    comment saying `expires` is a JWT `exp` (epoch seconds) to carry over, so a re-issue never
    lengthens a credential.
  - Just above `logout`, add `class LogoutSchema(BaseModel): reissue: bool = False`.
  - Change the signature to
    `def logout(request: Request, data: Optional[LogoutSchema] = None, db: Session = Depends(get_db)):`
  - After `_bump_token_version(db, user); db.commit(); _audit(...)`: when
    `data is not None and data.reissue`, read the presented token's `exp`
    (`jwt.decode(<bearer>, JWT_SECRET_KEY, algorithms=[JWT_ALGORITHM])["exp"]`, inside
    `try/except jwt.PyJWTError`, where failure means no re-issue). Return
    `{"status": "ok", "token": create_session_token(user.email, user.token_version, expires=exp)}`.
    Otherwise return `{"status": "ok"}` as before.
  - Extend the docstring with a paragraph on why `reissue` exists: the device passkey is a keystore
    copy of this same token, so without it signing out would kill the passkey. Also why `exp` is
    kept (logout must not become a refresh), and why this gives a stolen token nothing new.
- **Verify:** `python -m py_compile main.py && python -m pytest test_auth_hardening.py -q -p no:cacheprovider`
- **Done when:** all of `test_auth_hardening.py` passes, including tests 1 and 2.

### Task 3 — Backend suite + commit
- **Verify:** the full CI list from `ci-backend.yml:53`. It must match the baseline.
- **Commit:** `feat(backend): logout can re-issue the device passkey's token`

## Flutter

### Task 4 — Red: revokeSession behaviour tests + wiring guards
- **Files:** new `flutter_app/test/server_logout_test.dart`.
- **Change:** in `setUp`, `SharedPreferences.setMockInitialValues({})`,
  `FlutterSecureStorage.setMockInitialValues({})`, and
  `AuthService.instance.client = MockClient(...)` (from `package:http/testing.dart`). Tests:
  1. It posts to `/api/auth/logout` with the **captured** header: prefs hold `session_token: 'later'`
     and `revokeSession({'Authorization': 'Bearer tok-1'})` is called. After
     `await AuthService.instance.pendingRevocation`, exactly one POST, path `/api/auth/logout`,
     `Authorization: Bearer tok-1`, body `{"reissue": false}`.
  2. With `keep:` it asks for a re-issue and stores the fresh token. With a passkey saved
     (`ada@example.com`, `tok-1`), the mock answers `{"status":"ok","token":"tok-2"}`. The body has
     `reissue: true`, and `PasskeyStore.instance.read()` then gives `token == 'tok-2'`, with the
     email and name unchanged.
  3. A late re-issue does not bring back a passkey that a sign-in cleared. The mock handler runs
     `await PasskeyStore.instance.clear()` before answering with `tok-2`. Afterwards `read()` is
     null.
  4. A failure leaves the passkey alone and still settles: the mock throws
     `const SocketException('offline')`, then separately answers 500. `pendingRevocation` completes,
     and the passkey keeps `tok-1`.
  5. No header means no request: `revokeSession({})` makes zero calls.
  6. The request is bounded. `AuthService.kLogoutTimeout` is 10 s. With
     `AuthService.instance.logoutTimeout = 50 ms` and a mock that never answers (a `Completer`),
     `pendingRevocation` completes within 2 s of real time and the passkey is untouched.
     *(Changed mid-build from a `testWidgets` fake clock: `pendingRevocation` is a singleton future
     chained across tests, and chaining it across fake and real zones is fragile. The seam follows
     `TileCache.client`.)*
  7. Wiring guard, source read (the pattern of `home_poll_wiring_test.dart`). In `main.dart`'s
     `_logOut` body, `AuthService.authHeaders()` comes before `prefs.clear()`, and `revokeSession(`
     comes after `PasskeyStore.instance.save(`.
  8. Wiring guard. In `login_page.dart`'s `_completePasskeySignIn`, `pendingRevocation` comes before
     `PasskeyStore.instance.read()`.
- **Verify:** `cd flutter_app && flutter test test/server_logout_test.dart`
- **Done when:** it fails to compile (`revokeSession` / `pendingRevocation` / `client` undefined).
  Paste the failure.

### Task 5 — Green: AuthService.revokeSession
- **Files:** `flutter_app/lib/services/auth_service.dart`: imports, and a new block right after
  `authHeaders()` (~L369), before `signOut()`.
- **Change:**
  - imports: `import 'package:flutter/foundation.dart' show visibleForTesting;`,
    `import 'json_body.dart';` and `import 'passkey_store.dart';`
  - `@visibleForTesting http.Client client = http.pinnedClient;` with the comment "swappable for
    tests, as `TileCache.client`".
  - `static const Duration kLogoutTimeout = Duration(seconds: 10);` and
    `@visibleForTesting Duration logoutTimeout = kLogoutTimeout;` (the seam for test 6).
  - `Future<void> _revoking = Future.value();` and `Future<void> get pendingRevocation => _revoking;`
  - `void revokeSession(Map<String, String> auth, {PasskeyRecord? keep})`: returns at once when
    `auth` is empty. Otherwise `_revoking = _revoking.then((_) => _revoke(auth, keep));`, which
    chains back-to-back sign-outs so an older re-issue can never land after a newer one.
  - `Future<void> _revoke(...)`:
    `client.post(uri, headers: {...auth, 'Content-Type': 'application/json'}, body: jsonEncode({'reissue': keep != null})).timeout(logoutTimeout)`.
    When `keep != null` and the status is 200, use `decodeJsonMap(res.body)?['token']`. If that is
    a non-empty String and `PasskeyStore.instance.read()` still has `email == keep.email`, `save` it
    with the same email and name. `catch (_) {}` with a comment explaining why: a sign-out always
    completes on the device.
  - Doc comments on `revokeSession` / `pendingRevocation` cover: capture before `prefs.clear()`
    (why), fire-and-forget (why), and "signs out everywhere, including passkeys on other phones".
- **Verify:** `flutter test test/server_logout_test.dart`
- **Done when:** tests 1–6 pass and guards 7–8 still fail.

### Task 6 — Green: wire `_logOut`
- **Files:** `flutter_app/lib/main.dart` `_logOut` (~L486–L529).
- **Change:** between `final prefs = await SharedPreferences.getInstance();` and
  `await prefs.clear();`, insert `final auth = await AuthService.authHeaders();` and
  `final ownPasskey = passkey != null && passkey.email == prefs.getString('user_email');` with a
  comment on why the header is captured here (secure_http's automatic header reads prefs inside
  `send()` and would race `clear()`). After the `if (passkey != null) { ... save ... }` block,
  insert `AuthService.instance.revokeSession(auth, keep: ownPasskey ? passkey : null);` with a
  comment on why it goes after the re-save. Add one paragraph to `_logOut`'s doc comment saying the
  session now ends on the server too. Touch no other line.
- **Verify:** `flutter test test/server_logout_test.dart`
- **Done when:** guard 7 passes.

### Task 7 — Green: passkey sign-in waits for a pending revocation
- **Files:** `flutter_app/lib/login_page.dart` `_completePasskeySignIn` (~L205).
- **Change:** inside the `try`, before `final record = await PasskeyStore.instance.read();`, insert
  `await AuthService.instance.pendingRevocation;` with a two-line comment: a sign-out moments ago
  may still be swapping this passkey's token, and the old one is already dead on the server.
- **Verify:** `flutter test test/server_logout_test.dart`
- **Done when:** all 8 tests pass.

### Task 8 — Flutter suite + commit
- **Verify:** `flutter analyze --no-fatal-infos` (No issues found) and `flutter test` (baseline
  count + 8, 0 failures). `git diff --stat` shows only the four flutter files.
- **Commit:** `feat(flutter): signing out revokes the session on the server`

## After the build

- Phase 6: `/code-review high` (auth-touching), with results in `review.md`.
- Phase 7: re-run the baseline, and resolve the branch as you choose.
- **When `feat/fcm-push` merges,** rebase onto `main`. Resolve `_logOut` (fcm adds
  `PushService.instance.signOut()` after `ConnectService.instance.disconnect()`, which is a
  different hunk). Rewrite the fcm comment in `_bump_token_version` that says "The app itself does
  not call logout when someone signs out".
