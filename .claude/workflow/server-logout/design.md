# Server-side sign-out — design

Phase 1 artifact · slug `server-logout` · 2026-09-25

## Problem

Signing out of GoYo does not end the session. The backend gained `POST /api/auth/logout`
(`backend/main.py`, `def logout`), which bumps `users.token_version` through
`_bump_token_version` and so kills every token the account holds. Nothing in `flutter_app/lib`
calls it. `AuthService.signOut()` (`services/auth_service.dart`) only signs out of Google, and
`_logOut` (`main.dart`) clears SharedPreferences and puts the passkey back. The token itself stays
valid for the rest of its 30 days. Anyone who copied it off a lost, shared or rooted phone (it sits
in plain SharedPreferences as `session_token`) keeps full `/api/app` and `/api/connect` access after
the owner has signed out. Closing that gap is the whole reason the route exists.

### The passkey makes the obvious fix break something

The device passkey is not a separate credential. `login_security_page.dart` enrols it by copying
**the current session token** into the keystore (`PasskeyStore.save(token: prefs['session_token'])`),
and `login_page.dart`'s `_completePasskeySignIn` signs back in by putting that token back into
`session_token`. So a plain logout call bumps `token_version`, which kills the passkey's copy as
well. The next tap on the passkey shortcut then gets a 401 and shows "Your passkey has expired",
and the passkey is cleared. The shortcut only appears on the signed-out login screen, so the passkey
could never be used. That is exactly the bug `_logOut`'s doc comment says was fixed when it stopped
letting `prefs.clear()` wipe the passkey.

## Approach

**Call logout from sign-out, and have the server re-issue the passkey's token when this device holds
one (option C).**

1. **Backend.** `POST /api/auth/logout` accepts an optional JSON body `{"reissue": true}`. It still
   bumps `token_version`, which kills every existing token: the plain-prefs copy, other phones, and
   the passkey's old copy. When `reissue` is set and the caller presented a live session, it also
   returns `{"status": "ok", "token": <new token at the new version>}`. **The new token keeps the
   presented token's `exp`**, so logout can never be used to get a token that lasts longer than the
   one sent in. Without the body, or with no token or a dead token, the response is the same bare
   `{"status": "ok"}` as today, so older app builds are unaffected.
2. **Flutter · `AuthService.revokeSession(auth, {PasskeyRecord? keep})`.** It posts to
   `/api/auth/logout` through the `secure_http.dart` client (`pinnedClient`) with the Bearer header
   the caller captured, plus `{"reissue": keep != null}`, with a **10 s timeout**. It is
   fire-and-forget: it returns `void` and keeps the in-flight future as
   `AuthService.pendingRevocation`. If a fresh token comes back, it is written into `PasskeyStore`,
   but only when the store still holds a passkey for `keep.email`. If someone else signed in during
   the round trip, that sign-in has already cleared the passkey, and the late write does nothing.
   Every failure is swallowed, because a sign-out must always complete on the device.
3. **Flutter · `_logOut` (`main.dart`).** Before `prefs.clear()`, it captures
   `AuthService.authHeaders()` and decides whether the passkey belongs to the account signing out
   (`passkey.email == prefs['user_email']`). After `prefs.clear()` and after the passkey has been
   re-saved, it calls `revokeSession(auth, keep: …)`.
   *Why start the request after the wipe and not before it:* the token is safe once it has been
   captured. Starting the request after the re-save means a fast re-issue cannot land first and then
   be overwritten by `_logOut` putting back the old, now-dead token. The two local writes take
   milliseconds, and the sign-out UI waits on neither of them.
   *Why the explicit header:* `secure_http`'s automatic `Authorization` header reads
   `session_token` asynchronously inside `send()`. A request sent just before `prefs.clear()` would
   race the wipe and could go out with no token, and the server would treat it as a no-op 200.
4. **Flutter · `_completePasskeySignIn` (`login_page.dart`)** awaits
   `AuthService.instance.pendingRevocation` before it reads the passkey. Without that, a tap on the
   shortcut within the round trip would spend the old token that the server has just killed. The
   wait is at most the 10 s timeout, and the page already shows its spinner at that point.

**Rejected:**
- *A · Revoke, and drop the passkey on sign-out.* This is simple and fully closes the gap, but it
  makes the passkey unusable by construction and brings back the bug `_logOut` documents.
- *B · Skip the logout call when a passkey is enrolled.* No backend change, but the gap stays open
  for exactly the users who kept a credential on the device, and the plaintext `session_token` copy
  (the one most likely to be lifted) survives.
- *D · Per-device sessions (a server session table, logout only this device, a device-bound passkey
  refresh credential).* This is the right long-term model, and it is what the logout docstring's "a
  token carries no device identity" is waiting for. It needs a migration, a lookup on every token
  check and admin UI, so it is out of scope here.

### Does re-issue give a stolen token new powers?

No meaningful ones. A caller with a live token can already use it until its `exp`. Re-issue returns
an equivalent token for the same account with the same `exp`, so it extends nothing. What it adds is
"kill every other session and keep mine". A thief using that signs the owner out, which the owner
notices. The owner then signs back in with Google and gets a token at the same new version, and
their next sign-out bumps the version again and kills the thief's token. Re-issue never lets a
lifted token survive the owner's sign-out.

### Semantics, stated plainly

Signing out signs the account out **everywhere**, as the logout docstring already says: other
phones, other tabs, and **passkeys enrolled on other devices**. Those passkeys hold the old version
and will show "Your passkey has expired" on their next use. Only the device that signed out keeps a
working passkey, because it asked for a fresh one. On `feat/fcm-push` the bump also deletes every
push-device row for the account. The phone that signed out registers again on its next sign-in.

## Scope

**In scope**
- `backend/main.py`: an optional `reissue` body on `logout`, an `exp` passthrough on
  `create_session_token`, and docstrings.
- `flutter_app/lib/services/auth_service.dart`: `revokeSession`, `pendingRevocation`, and a
  `@visibleForTesting` HTTP client seam, following the `TileCache.client` pattern.
- `flutter_app/lib/main.dart`: the `_logOut` wiring.
- `flutter_app/lib/login_page.dart`: the passkey sign-in waits for `pendingRevocation`.
- Tests: `backend/test_auth_hardening.py`, a new `flutter_app/test/server_logout_test.dart`, and a
  source-reading wiring guard for `_logOut` (the pattern of `home_poll_wiring_test.dart`).

**Out of scope, with reasons**
- **Account deletion (`login_security_page.dart` `_submitDeletionRequest`).** Verified, no change.
  `POST /api/app/deletion-requests` → `_soft_delete_account` → `_bump_token_version` already revokes
  on the server. The page then clears the passkey and prefs. A logout call there would carry an
  already-dead token and be a no-op 200. (Admins are exempt from the soft delete, and so from the
  bump, but the app offers admins no deletion path worth the scope.)
- **Retrying an offline sign-out later.** A sign-out made offline leaves the token valid until its
  `exp`, which is the fire-and-forget trade-off asked for. A retry queue would have to keep the old
  token on disk after sign-out so it could be replayed, which is the exposure this change closes.
- **The admin dashboard's sign-out.** It also never calls logout. That is a separate web client and
  goes in as a follow-up note.
- Anything to do with Google/Apple sign-in racing `pendingRevocation`. The account picker takes
  longer than the round trip, and a late passkey write is guarded by the email check.

## Touched surfaces

| Component | File | Change |
|---|---|---|
| backend | `backend/main.py` `logout`, `create_session_token` | optional `reissue`, same-`exp` re-issue |
| backend | `backend/test_auth_hardening.py` | 4 new tests |
| flutter | `lib/services/auth_service.dart` | `revokeSession`, `pendingRevocation`, client seam |
| flutter | `lib/main.dart` `_logOut` | capture header before the wipe, revoke after the passkey re-save |
| flutter | `lib/login_page.dart` `_completePasskeySignIn` | `await pendingRevocation` |
| flutter | `test/server_logout_test.dart` (new) | revokeSession behaviour + `_logOut` wiring guard |

## Data & API changes

No migration and no new column.

`POST /api/auth/logout`
- Request: `Authorization: Bearer <session token>` (as before). Optional body `{"reissue": bool}`.
  A missing or empty body is treated as `reissue: false`.
- Response: always 200. `{"status": "ok"}`, plus `"token": "<jwt>"` only when `reissue` is true and
  the presented token was live. The new token's `tv` is the new version and its `exp` equals the
  presented token's `exp`.
- `create_session_token(email, token_version=0, expires=None)`: when `expires` is given it is used
  for `exp`, otherwise `utcnow() + 30 days` (unchanged for every existing caller).

## Risks & unknowns

- **Lost response.** If the server commits the bump but the client never reads the response
  (timeout or dropped connection), the passkey keeps a dead token. Its next use shows "Your passkey
  has expired" and clears it, and the traveller signs in with Google. The app degrades; nothing is
  lost.
- **Offline sign-out** leaves the token valid until `exp`. This is the accepted trade-off above.
- **Other devices' passkeys** stop working after any sign-out. This is intended ("signs out
  everywhere") but new: until now nothing but expiry killed a passkey.
- **`_TV_TTL_S` cache (30 s).** Another worker with a warm cache entry may accept the old token for
  up to 30 s after logout. This is the existing, documented trade, and the worker that handled the
  logout pops its own entry.
- **Merge with `feat/fcm-push`.** It edits `_logOut` (adds `PushService.instance.signOut()` after
  `ConnectService.instance.disconnect()`) and `_bump_token_version`'s comment, which reads "The app
  itself does not call logout when someone signs out". That comment becomes false with this change.
  Rebase onto `main` once fcm-push merges, then fix the comment. The `_logOut` hunks touch different
  lines, so a clean or trivial merge is expected. `PushService.signOut`'s own unregister may get a
  401 if our bump lands first, which is harmless because the bump already deleted the push rows.
- **FastAPI optional body.** `data: Optional[LogoutSchema] = None` has to accept a request with no
  body. The existing `test_logout_without_a_token_is_still_a_clean_200` covers this, and a new test
  will cover no-body-with-token.
