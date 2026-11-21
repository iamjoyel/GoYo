# Session token in secure storage — review

`/code-review high` over the working-tree diff (auth), 2026-11-21. No Critical
or Major findings.

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 1 | Minor | `read()` threw `SessionTokenUnavailable` even when a write/clear made the token known while the failing load was in flight (`session_token_store.dart` read catch) | **Fixed**: returns the known token; test "a load that fails after a sign-in stored a token returns that token" (proven red without the fix) |
| 2 | Minor | `write()` removed the plaintext copy before the keystore write, so a kill in between lost a still-valid session | **Fixed**: store first, then remove the legacy copy. Not fixed: on a failed write the old keystore token is deleted even when it is the same account's (kept as the safe default for account switches; rare) |
| 3 | Minor | The account-mismatch check in `_load` skipped the legacy plaintext token | **Fixed** (`_belongsTo` on both); test "a plaintext token naming another account is not migrated" |
| 4 | Pre-existing | Account deletion's `if (!mounted) return;` (two of them) skipped the passkey / token / prefs wipe when the page closed mid-request, leaving the deleted account signed in | **Fixed**: only the snackbar and navigation need the page; the wipe and `AuthSync.bump()` always run. Source test added |
| 5 | Nit | A keystore that refuses at sign-in gives a session that ends at the next launch, with nothing recorded | **Skipped**: needs a new telemetry metric name, which the backend may not accept; noted in the PR |
| 6 | Nit | The store's serial queue, if first used in a test's `setUp`, hangs `testWidgets` bodies | **Documented** on `resetForTest` (the global `flutter_test_config.dart` reset covers the normal case) |

Mutation checks run during the build (each made the named tests red, then
reverted): attaching the token from prefs in `secure_http`; clearing the store
before `_logOut` captures the header; dropping `SessionTokenStore.clear()` from
`SessionGuard._end`; dropping the read-catch fix.
