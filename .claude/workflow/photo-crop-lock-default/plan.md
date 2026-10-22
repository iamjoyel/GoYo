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

## Verification (2026-10-21, `Medium_Phone_API_36.1`, Android 16)

Debug x64 build against local `dev_sqlite.py` (`GOYO_API_BASE=http://127.0.0.1:8000`,
`adb reverse tcp:8000 tcp:8000`), two throwaway local accounts whose sessions were put
into the debug build's prefs with `run-as`. Test photo: a 1200×1600 portrait stored
sideways with EXIF Orientation 6. Screenshots in `screens/`.

- Avatar: circle crop over a square frame; stored file JPEG 1080×1080, no EXIF tag,
  upright; Profile shows it upright.
- Backend stopped: "You're offline — connect and try again." (was silent).
- Card: 3:4 frame; stored JPEG 1200×1600, upright; shows on another traveller's deck
  and on the match profile's 260 px hero.
- New account: no prompt opening Connect, create form has no lock switch; after the
  card exists the editor's switch is OFF.
- Existing profile with no stored choice: the editor's switch is ON. The one-time
  prompt itself could not be seen: the emulator has no screen lock, so `unlock`
  answers without UI (covered by `connect_gate_default_test`).
- Found here and fixed (1a47324): uCrop's untintable white control strip; controls hidden.
- Release (R8) x64 build with a throwaway `-t` entry (deleted): both shapes crop and
  return bytes, both cancels return null, no FATAL/ClassNotFound in logcat. No keep
  rules needed.
