# Local data by account ID: review

`/code-review high` on the working tree, 2026-11-25. It found no Critical or Major findings.

| # | Severity | Where | Finding | Outcome |
|---|----------|-------|---------|---------|
| 1 | Pre-existing (Minor) | `auth_service.dart` `_revoke` | The logout re-issue matched the kept passkey by address. Another account enrolling at the same address mid-logout lost its token. | **Fixed:** the passkey is now matched by its token too. Test `nor one another account enrolled at the same address` failed in the first full run, before the fix compiled, and passes now. |
| 2 | Minor | `account_identity.dart` `current` | A sign-in whose token `uid` and server `id` disagreed recorded "unknown", but later adoption from the token undid that. | **Fixed:** "unknown" is recorded as `account_id = 0`, and adoption only happens when no answer was ever recorded (`needsAdopting`). Test `a sign-in recorded as unknown is not adopted from its token later`. |
| 3 | Nit | `session_guard.dart` `renewIfDue` | The ID was adopted after an await without re-checking the session. | **Fixed:** the record now also requires `user_email` to be unchanged. |
| 4 | Nit | `auth_service.dart` `AuthResult.fromResponse` | Nothing tested `accountId`. | **Fixed:** test `a sign-in carries the account the server answered with`. |
| 5 | Nit | `login_security_page.dart` | The passkey toggle was judged by address only. | **Fixed:** it now uses `PasskeyStore.belongsTo(email, AccountIdentity.current())`. |

After the fixes, `flutter analyze --no-fatal-infos` reports no issues and `flutter test` passes
all 1599 tests (baseline 1576).
