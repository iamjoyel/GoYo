# Passkey survives retryable failures — design

## Problem

A traveller taps "Sign in with passkey", passes the fingerprint check, and the
app looks their account up (`GET /api/app/user/{email}`). Any answer other than
200 deleted the passkey from the phone and said "That account is no longer
available". A 502 during a deploy, a 429 from the limiter or a 500 from a
database blip therefore destroyed a working credential and told the traveller
their account was gone. Recurring bug shape 2: a network failure is not a fact
about the world.

## What the backend actually says (read at cac565f)

The lookup passes `OwnershipGuardMiddleware` (the `{email}` segment is the
caller) and then `get_user_profile`.

| Answer | Where | Means |
|---|---|---|
| 200 + `UserSchema` JSON | `get_user_profile` | live account, token accepted |
| 401 `Please sign in again to continue` | `OwnershipGuardMiddleware` via `bearer_email` → `decode_session_token` | token missing, bad signature, expired, past the absolute lifetime, a signup ticket, another account's, or revoked (`token_version` bumped by sign-out elsewhere, suspension `_set_user_status`, deletion) |
| 404 `User not found` | `get_user_profile` | no row: the account was purged (a purged account's token can still decode at tv 0, since a missing row reads as version 0) |
| 500 | anywhere | DB down: `_current_token_version` returns -1 and accepts the token, then the route's query fails |
| 429, 502/503/504, other | limiter, Caddy, Cloudflare | no verdict |

A soft-deleted (`Deleted`) account answers 200 here (the route reactivates it),
or 401 if the deletion revoked its tokens. Suspension always revokes, so it is
a 401.

## Approach

Move the lookup and its verdict out of `login_page.dart` into
`lib/services/passkey_sign_in.dart`:

- `passkeyVerdictFor(status, body)` names the cases: 200 with a JSON object →
  `live`; 401 → `refused`; 404 whose `detail` is `User not found` →
  `accountGone`; everything else (429, 5xx, a bare/HTML 404, an unreadable 200)
  → `unreachable`.
- `PasskeySignIn.instance.check(record)` sends the lookup with the passkey's
  token as an explicit Bearer header (pinned client; seam for tests), maps a
  timeout or transport error to `unreachable`, and clears the passkey **only**
  for `refused` / `accountGone`, and only if the stored passkey still holds
  that token.
- `login_page.dart` shows "Your passkey has expired…" / "That account is no
  longer available…" for the two invalid verdicts (copy unchanged), and for
  `unreachable` "Couldn't reach GoYo. Please try again." with a "Try again"
  action that re-opens the biometric challenge. The passkey shortcut stays.

The page no longer writes the passkey token into `session_token` before the
lookup: the explicit header replaces that, so a failed lookup leaves no
half-session behind. The token is still stored after `settleEndedSession`.

Rejected: classifying inline in `login_page.dart` (no HTTP seam, so untestable
without a biometric widget harness); treating any 404 as "gone" (a proxy or a
mid-deploy 404 is not a verdict); requiring the 401's body text (only our auth
layer emits 401, and a copy change would then strand dead passkeys forever).

## Other clear sites checked

- `SessionGuard` renewal — never clears the passkey; ends a session only on a
  401 from `/api/auth/refresh`, re-saves the passkey on a 200. No bug.
- **`SessionGuard.settleEndedSession` — same bug shape (found in review).** It
  read the passkey, ran `prefs.clear()` and re-saved only a non-null record, so
  a failed keystore read wiped the passkey's metadata. Now
  `PasskeyStore.keepAcross(wipe)` keeps the metadata across the wipe without
  reading the keystore. `main.dart _logOut` has the same pattern; it is #71's
  logout code, left for after #71.
- `AuthService.revokeSession` (logout) — keeps the passkey on any failure. No
  bug. Logout code is #71's; not touched.
- `login_security_page.dart` — clears on the traveller's own "remove passkey"
  and after a successful account deletion. Correct.
- `login_page.dart` `_completeOAuthSignIn` — clears another account's passkey
  on a successful sign-in. Correct.
- **`PasskeyStore.read()` — same bug shape.** A keystore read that *throws*
  (iOS keychain before first unlock / during prewarm, a transient Android
  keystore error) was treated as "no token" and `read()` then called `clear()`,
  deleting the passkey for good. Fix: a failed read returns null for this call
  but clears nothing; only a read that succeeds and finds no token is a
  half-record to sweep.

- **`login_page.dart`, `record == null` at the tap** — called
  `_forgetPasskey()`. With the store fix, null can now mean "the keystore read
  failed", so the page only hides the shortcut; `read()` itself already sweeps
  a genuine half-record. `_forgetPasskey` had no other caller and is removed.
- **Shortcut drawn for another email than the passkey now holds** — the page
  refreshes the shortcut and asks to try again rather than look one account up
  and sign in as another. (Only reachable if the passkey was re-enrolled while
  the page stayed open.)

Known and NOT fixed (pre-existing, rare): `_readToken`'s one-time migration of
a pre-keystore plaintext token deletes the plaintext copy even when the
keystore write failed, so on a device with no usable keystore the passkey works
once and is then gone.

## Scope

In: `login_page.dart` passkey path, new `passkey_sign_in.dart`,
`passkey_store.dart` read failure, tests. Out: logout path (#71), any backend
change, per-device sessions.

## Touched surfaces

flutter_app only: `lib/login_page.dart`, `lib/services/passkey_sign_in.dart`
(new), `lib/services/passkey_store.dart`, `test/passkey_sign_in_test.dart`
(new), `test/passkey_store_read_failure_test.dart` (new),
`test/login_session_notice_test.dart` (source marker update).

## Data & API changes

None. The client now relies on two backend contracts, named in code: the
ownership guard's 401 and `get_user_profile`'s 404 `User not found`.

## Risks & unknowns

- If the backend's 404 detail text changes, a purged account's passkey would
  read as `unreachable` and stay until the traveller removes it or signs in
  with Google/Apple (which replaces it). Safe direction to fail.
- A token whose account is suspended reads as `refused` and is cleared: the
  suspension revoked it, so it can never work again anyway.
