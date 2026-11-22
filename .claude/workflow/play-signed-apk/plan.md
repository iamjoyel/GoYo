# GitHub release APK — plan

Started from another session's brief (which fixed the scope and acceptance criteria), so the
design and plan gates were taken as approved by that brief. The change is ~5 small files with no
app code; it was built in this session rather than by per-task subagents, and reviewed by
`/code-review high` (phase 6).

## Baseline (phase 2)

- Worktree `.worktrees/play-signed-apk`, branch `fix/play-signed-apk` from `a9140c1`.
- `flutter build apk --debug` in the worktree (no `key.properties` there: gitignored).
- Repo state checked 2026-11-21: 0 tags, 0 releases, 0 `cd.yml` runs (`gh api`), so no
  debug-signed APK was ever published.
- `actionlint` is not installed; workflows are checked with js-yaml + `bash -n` per `run:` block +
  a SHA-pin and `needs`/`steps.*.outputs` reference check (scratch script, not committed).

### Task 1 — verifier test (red)
- **Files:** `scripts/test-verify-play-apk.sh`
- **Change:** cases: fake APK, missing APK, empty and malformed fingerprint, debug APK vs a
  non-matching fingerprint, wrong versionCode, wrong versionName, and the debug APK's own
  fingerprint in colon form (identity checks pass, only "debuggable" fails).
- **Verify:** `bash scripts/test-verify-play-apk.sh <app-debug.apk> <name> <code>` → all FAIL
  (verifier missing). Done.

### Task 2 — verifier (green)
- **Files:** `scripts/verify-play-apk.sh`
- **Change:** aapt2 badging → id `com.goyonders.goyo`, versionCode, versionName; apksigner
  `verify --print-certs` → exactly one distinct signer SHA-256 equal to the expected one; not
  debuggable. `--print-cert-sha256` helper. Tools from `$BUILD_TOOLS` or newest
  `$ANDROID_HOME/build-tools`; Java from `$JAVA_HOME`.
- **Verify:** same command → `all verify-play-apk tests passed`.

### Task 3 — cd.yml
- **Files:** `.github/workflows/cd.yml`
- **Change:** drop the `android-apk` job and `softprops/action-gh-release`; `release` job reads
  the version from tag `v<name>+<code>` and `pubspec.yaml`, fetches the one `.apk` on the draft
  release for the tag via `gh`, runs the verifier with `vars.PLAY_APP_SIGNING_SHA256`, then
  uploads the web bundles and publishes the draft. Owner steps in the header comment.
- **Verify:** workflow lint script → every `run:` block parses, all `uses:` SHA-pinned.

### Task 4 — Gradle fallback
- **Files:** `flutter_app/android/app/build.gradle.kts` (signing comment ~l.17, release
  buildType ~l.77)
- **Change:** without `key.properties`: `versionNameSuffix = "-debugsigned"` on release; a
  `doFirst` on `preReleaseBuild` that throws when `CI=true`, else logs a quiet-level warning.
- **Verify:** in the worktree, `CI=true flutter build apk --release` fails with the message;
  `CI=true flutter build apk --debug` succeeds; `flutter build apk --release` (no CI) succeeds
  and aapt2 shows versionName `1.0.2-debugsigned`.

### Task 5 — CI runs the verifier test
- **Files:** `.github/workflows/ci-flutter.yml`
- **Change:** after "Build debug APK", run the test script on that APK; add
  `scripts/*verify-play-apk.sh` to both path filters.
- **Verify:** workflow lint script; the test passes against the worktree's fresh debug APK.
