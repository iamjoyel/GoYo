# Local data by account ID: plan (as built)

The task brief from the coordinating session was the approved spec. The baseline on `fe6fb1f`:
`flutter analyze --no-fatal-infos` found no issues, and `flutter test` passed all 1576 tests.

### Task 1: account ID helper
- **Files:** `flutter_app/lib/services/account_identity.dart` (new);
  `session_guard.dart` (`SessionClaims.uid`, `readSessionClaims`).
- **Change:** add `AccountIdentity.{prefsKey, stored, ofToken, resolve, current, record}`.
  `resolve` takes the token's `uid` and the server-reported `id`, and returns null when they
  disagree. `current` adopts the ID from the keystore token after an upgrade.
- **Verify:** `flutter test test/local_account_id_test.dart`, group `AccountIdentity`.

### Task 2: regression tests, red first
- **Files:** `flutter_app/test/local_account_id_test.dart`.
- **Change:** add 20 tests covering the Nearby history, the ended-session settle, the
  SessionGuard checks, the session token and the passkey. They ran against stubs that keep the
  old behaviour. 17 failed, and the output is in `red-run.txt`.

### Task 3: Nearby history by account
- **Files:** `lib/services/offline_store.dart`.
- **Change:** `fileForAccount(int?)` returns `goyo_nearby_account_<id>.db`.
- **Change:** `_current` awaits `AccountIdentity.current()`, then reads the ID synchronously.
- **Change:** `deleteAccountHistory` also deletes the account's address-hash file. Nothing
  else opens or deletes those files.

### Task 4: keep-or-wipe by account
- **Files:** `lib/services/session_guard.dart`.
- **Change:** add `endedAccountKey`. `settleEndedSession(int? accountId)` keeps data only when
  the IDs are equal and both known.
- **Change:** `_end` records the ended ID, and `account_id` goes with the session keys.
- **Change:** renewal and the 401 check treat a token for another ID as `mismatch`. A legacy
  token without `uid` is renewed at once.
- **Change:** a refresh records a missing ID, and never copies the token onto another account's
  passkey.

### Task 5: token and passkey
- **Files:** `session_token_store.dart`, `passkey_store.dart`, `auth_service.dart`,
  `login_page.dart`.
- **Change:** `_belongsTo` also checks the ID.
- **Change:** add `PasskeyStore.belongsTo(email, id)`, and `AuthResult.accountId`.
- **Change:** both sign-in paths settle by ID, and record `account_id` before `user_email`.

### Task 6: existing tests to the new API
- **Files:** `offline_store_account_test.dart`, `session_guard_test.dart`,
  `login_session_notice_test.dart`, `passkey_store_read_failure_test.dart`.
