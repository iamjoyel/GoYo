# Session token in secure storage — plan (as executed)

The brief from the starting session served as the approved design. Built
inline in this session (no per-task subagents), test-first where the code did
not exist yet, and mutation-checked where the wiring landed first (see
`review.md`).

Baseline (main a9140c1): `flutter analyze --no-fatal-infos` clean, `flutter
test` 1522 passed.

### Task 1 — Store
- **Files:** `flutter_app/lib/services/session_token_store.dart` (new),
  `flutter_app/test/session_token_store_test.dart`
- **Verify:** `flutter test test/session_token_store_test.dart`

### Task 2 — Source guard
- **Files:** `flutter_app/test/session_token_source_guard_test.dart`
- **Verify:** red against the old callers, green after task 3

### Task 3 — Route every reader and writer
- **Files:** `services/secure_http.dart` (`attachSession`),
  `services/auth_service.dart` (`authHeaders`), `services/connect_service.dart`
  (`authFrame`, close on unreadable keystore), `services/session_guard.dart`
  (endNow, renewIfDue, `_verify`, `_refresh` → `replace`, `_end` → `clear`),
  `login_page.dart` (both sign-ins → `write`), `login_security_page.dart`
  (passkey enrolment read, deletion `clear`), `main.dart` (`_logOut` → `clear`
  after capturing the header)
- **Verify:** `flutter analyze --no-fatal-infos`

### Task 4 — Test harness + wiring tests
- **Files:** `flutter_app/test/flutter_test_config.dart` (per-test store reset
  and an in-memory keystore channel), `test/session_token_wiring_test.dart`,
  updates to `session_guard_test`, `push_register_once_test`,
  `login_session_notice_test`
- **Verify:** full `flutter test`

### Task 5 — Review fixes (see review.md)
