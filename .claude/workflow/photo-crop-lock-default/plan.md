# Photo crop + Connect lock off by default — plan

Approved design: the owner's plan of 2026-10-21, "PR C" (see `design.md`).
Branch `feat/photo-crop-lock-default`, worktree `.claude/worktrees/busy-darwin-ca4b26`.

## Baseline (before any change)

Recorded in phase 2; see the "Baseline" section at the end of this file.

## Build mode

Built inline in this session rather than one subagent per task. The tasks are
small and share one design, this session already held the whole context, and
the brief came from another session rather than from the owner at the phase 4
prompt. Phase 6's `/code-review` stands in for the per-task stage-A reviewer.

## Tasks

### Task 1: add image_cropper and the uCrop activity
- **Files:** `flutter_app/pubspec.yaml`, `flutter_app/pubspec.lock`,
  `flutter_app/android/app/src/main/AndroidManifest.xml`
- **Change:** `flutter pub add image_cropper:^12.2.1`; inside `<application>` add
  `com.yalantis.ucrop.UCropActivity`, portrait, `@style/Theme.AppCompat.Light.NoActionBar`
  (entry as the package README gives it). `git checkout --` the four generated
  plugin files `pub get` rewrites.
- **Verify:** `flutter analyze --no-fatal-infos`. **Done when:** it resolves and analyzes clean.

### Task 2: PhotoCrop service (red, then green)
- **Files:** new `flutter_app/test/photo_crop_test.dart`, new `flutter_app/lib/services/photo_crop.dart`
- **Change:** `enum PhotoShape { avatar, card }`; `PhotoCrop.specFor(shape)`
  (1:1 circle ≤1080 / 3:4 ≤1200×1600 q85); `PhotoCrop.pick(source:, shape:)`;
  `@visibleForTesting` `pickSeam` and `cropSeam`; `PhotoCrop.uiSettings(shape)`
  themed from `GoYo` (Android toolbar `ctaFill`/`onCta`, iOS "Use photo"/"Cancel").
  Web skips the crop.
- **Verify:** `flutter test test/photo_crop_test.dart` fails first (no file), then passes.
- **Done when:** specs, both cancels, pass-through and toolbar contrast in both themes pass.

### Task 3: Profile picture through PhotoCrop, failures visible
- **Files:** `flutter_app/lib/profile_page.dart` (~252-301), `flutter_app/test/photo_crop_test.dart`
- **Change:** `_pickImage` → `PhotoCrop.pick(shape: avatar)`; `_uploadImage(Uint8List)`
  sends `avatar.jpg`; non-200 → server `detail` or "Upload failed (code)."; thrown →
  `LoadOutcome.failed(classifyError(e)).message`; cancel silent. `@visibleForTesting
  static http.Client uploadClient` seam.
- **Verify:** widget tests in `photo_crop_test.dart`: cancel uploads nothing,
  the cropped bytes are what is sent, a 400 shows its detail, a socket error shows the offline line.

### Task 4: Connect main photo through PhotoCrop
- **Files:** `flutter_app/lib/connect_page.dart` `_pickMainImage` (~998-1044)
- **Change:** `PhotoCrop.pick(source: gallery, shape: card)`, drop `maxWidth`/`imageQuality`,
  upload the bytes as `main.jpg`.
- **Verify:** analyze; full `flutter test`.

### Task 5: three-state gate (red, then green)
- **Files:** new `flutter_app/test/connect_gate_default_test.dart`,
  `flutter_app/lib/services/connect_crypto.dart`
- **Change:** `_gateDecided`, `_gateReadFailed`; `gateDecided` getter;
  `settleGateDefault({required bool hasProfile})`; injectable `@visibleForTesting store`.
- **Verify:** new test red first, then green; `test/connect_crypto_test.dart` unchanged and green.

### Task 6: wire the gate
- **Files:** `flutter_app/lib/connect_page.dart` (`_fetchMyProfile`, `_ProfileSetupForm`
  lock row), `flutter_app/lib/main.dart` (`_challengeForConnect` only)
- **Change:** settle on 200/404; `if (!ConnectCrypto.gateDecided) return;` after the
  bind; lock row only when `widget.existing != null`.
- **Verify:** source check in `connect_gate_default_test.dart`; `nav_bar_lock_test` green.

### Task 7: verify on the emulator, and a release build
- Debug build against local `dev_sqlite.py`; circle crop → upright avatar; backend
  stopped → error snackbar; card crop on deck and hero; new account → no prompt, no
  switch, switch off after save; existing profile with key cleared → one prompt, switch on.
- Local release APK once to catch R8 stripping uCrop.

## Baseline

Taken 2026-10-21 at c2852fe, before any change (after `flutter pub get`, with the
four generated plugin files restored):

- `flutter analyze --no-fatal-infos`: **No issues found!**
- `flutter test`: **All tests passed!** (1102 tests)
