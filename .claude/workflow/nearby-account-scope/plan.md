# Offline Connect history scoped to the account — plan

Baseline (dfeb003, worktree `.worktrees/nearby-account-scope`,
branch `fix/nearby-account-scope`):
- `flutter analyze --no-fatal-infos`: no issues.
- `flutter test`: 1,319 passed.

Phase 4 ran inline, not through subagents. The change is one tightly coupled
fix across five files, and the parent session's brief fixed its scope. The
review comes from `/code-review high` (phase 6).

### Task 1 — failing tests
- **Files:**
  - `test/offline_store_account_test.dart`: per-account routing, restart,
    signed out, the soft end, a switch closing the old file, file naming,
    legacy drop, account deletion.
  - `test/mesh_sign_out_test.dart`: the service lets go; a refresh in flight;
    contacts, blocks and identity forget.
  - `test/nearby_sign_out_wiring_test.dart`: the three exits, plus the
    launch-time drop.
  - `test/support/mesh_fakes.dart`: `radioStops` and `forgets` counters.
- **Verify:** `flutter test` on the three files: compile errors or failures.

### Task 2 — `OfflineStore` routes to one file per account
- **Files:** `lib/services/offline_store.dart`
- **Change:**
  - Add `MeshHistoryFile`, which holds the SQL that used to sit in
    `OfflineStore`, as `_SqliteHistory`.
  - Add `OfflineStore.forTest(open, delete)`, `fileForAccount`, `legacyFile`,
    `dropLegacy` and `deleteAccountHistory`.
  - The account is read live from prefs `user_email`. Signed out: empty reads,
    dropped writes.
  - Remove the v2–v4 upgrade path: no account file ever existed below v5.

### Task 3 — identity, contacts and blocks can forget
- **Files:**
  - `lib/services/mesh_crypto.dart`: `forget()`.
  - `lib/services/mesh_service.dart`: `MeshKeys.forget()`.
  - `lib/services/nearby_contacts.dart`: `forgetAccount()`, with a generation
    guard in `load` and `seedOnce`.
  - `lib/services/mesh_blocks.dart`: `forgetAccount()`, with a generation
    guard in `load`.

### Task 4 — `MeshService.signOut()`
- **Files:** `lib/services/mesh_service.dart`
- **Change:**
  - Add an `_accountEpoch`.
  - `signOut()` does all the memory work before its first await, then
    `disable()`.
  - Guards in `enable`, `loadThreads` and `_refreshThreads`.

### Task 5 — wire the exits
- **Files:** `lib/main.dart` (`main`, `_releaseSession`, `_logOut`) and
  `lib/login_security_page.dart` (`_submitDeletionRequest`).

### Task 6 — verify
- `flutter analyze --no-fatal-infos`, then the full `flutter test`.
- `git restore` linux/ and macos/ generated files before committing.
