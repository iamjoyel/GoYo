# Passkey survives retryable failures — plan

Brief from the starting session stands in for the design and plan gates (it
named the cases, the tests and the checks). Built inline, not by per-task
subagents: three small files, one auth path.

## Baseline (worktree at cac565f, before any change)

Recorded after the run; see the bottom of this file.

### Task 1 — failing tests for the lookup verdict
- **Files:** `flutter_app/test/passkey_sign_in_test.dart` (new)
- **Change:** MockClient-stubbed `PasskeySignIn.instance.check(record)`:
  500, 429, 503, HTML 404, timeout, SocketException, unreadable 200 keep the
  passkey and read `unreachable`; 401 (revoked) clears it and reads `refused`;
  404 `User not found` clears it and reads `accountGone`; 200 keeps it and
  returns the profile; the request carries the passkey token as Bearer; a
  passkey replaced during the lookup is not cleared.
- **Verify:** `flutter test test/passkey_sign_in_test.dart` fails to compile
  (no `passkey_sign_in.dart`).

### Task 2 — failing test for a keystore read that throws
- **Files:** `flutter_app/test/passkey_store_read_failure_test.dart` (new)
- **Change:** mock the secure-storage method channel so `read` throws a
  PlatformException; `PasskeyStore.read()` returns null and the metadata
  survives; once the keystore answers again the passkey reads back.
- **Verify:** fails on the current `read()` (metadata cleared).

### Task 3 — `lib/services/passkey_sign_in.dart`
- `enum PasskeyVerdict { live, refused, accountGone, unreachable }`,
  `passkeyVerdictFor(int, String)`, `PasskeySignIn.check(record)` with a
  `client` / `timeout` seam; clears only on the two invalid verdicts and only
  if the stored passkey still holds that token.
- **Verify:** task 1 tests green.

### Task 4 — `PasskeyStore.read()` keeps the passkey on a failed read
- `lib/services/passkey_store.dart` `read()` / `_readToken`: distinguish a
  read that failed from one that found nothing; only the latter clears.
- **Verify:** task 2 test green, `test/passkey_store_test.dart` still green.

### Task 5 — `login_page.dart` uses the verdict
- `_completePasskeySignIn` (line ~242): drop the pre-lookup
  `session_token` write; call `PasskeySignIn.instance.check(record)`;
  `refused` → existing "expired" copy, `accountGone` → existing "no longer
  available" copy (both forget the shortcut), `unreachable` → "Couldn't reach
  GoYo. Please try again." with a "Try again" SnackBarAction that calls
  `_loginWithPasskey` (biometric again). `_showError` gains an optional
  action. Same message for the outer catch.
- `test/login_session_notice_test.dart`: the marker `res.statusCode != 200`
  becomes the verdict check.
- **Verify:** `flutter analyze --no-fatal-infos`, full `flutter test`.

### Task 6 — review, commit, PR
- `/code-review high`, `review.md`, restore generated plugin files, commit via
  `git commit -F`, push, `gh pr create` against main. No merge.

## Baseline result (cac565f, new tests held out)

- `flutter analyze --no-fatal-infos`: No issues found.
- `flutter test`: +1319, All tests passed.
