# iOS build on Codemagic — review

Branch `feat/ios-codemagic`, 7 commits on top of `main` 892967a (8 files, +183/−5).
Every task passed stage A (an independent read-only reviewer per commit) and
stage B (fit). The whole branch then went through `/code-review high`.

## Per-task reviews (phase 4)

| Task | Commit | Stage A | Stage B |
|---|---|---|---|
| 1 Nearby Chat permission (TDD) | 24dd641 | PASS | PASS |
| 2 Info.plist purpose strings | e4d9c7b | PASS | PASS, nit N2 |
| 3 Sign in with Apple entitlement | f62f8db | PASS | PASS |
| 4 Podfile | d6a7d40 | PASS | PASS |
| 5 codemagic.yaml | e0828a3 | PASS | **finding**: `xcode-project use-profiles` searched every `*.xcodeproj`, and `macos/Runner` shares the bundle id. Fixed by the implementer in 504e0ec, which passed stage A. |
| 6 CODEBASE_MAP bullet | 1aa7d16 | PASS | PASS, nit N1 |

## Branch review (`/code-review high`), by severity

### Critical
None.

### Major
- **M1 · `mesh_service.dart:274` — first tap on iPhone may say "Turn on
  Bluetooth".**
  - **Cause:** bluetooth_low_energy_darwin 6.2.1 builds `CentralManager` with
    state `unknown` and fetches the real state asynchronously (`_initialize` →
    `_getState`). `enable()` reads `_central.state` synchronously, straight
    after the permission prompt. `authorize()` throws `UnsupportedError` on
    Darwin, so nothing in between waits.
  - **Scenario:** `MeshService.instance` is first touched by that tap, so the
    state is still `unknown` and the user sees "Turn on Bluetooth to continue"
    with Bluetooth on. A second tap works.
  - **Fix:** when the state is `unknown`, wait for the first `stateChanged`
    event, with a short timeout, before deciding. Keep it a pure, testable
    helper, like `meshPowerFor`.
  - **Status:** unverified on hardware. It needs an iPhone, but the code path
    is unambiguous.
- **M2 · `codemagic.yaml:26` — `xcode: latest` is unpinned while Flutter is
  pinned.**
  - **Scenario:** a Codemagic image rollout to an Xcode that Flutter 3.41.6 or
    a pod doesn't support breaks builds with no repo change. Each failed
    attempt burns 10–20 of the 500 free minutes.
  - **Fix:** pin the version the first green build used. It can't be pinned
    sensibly before one build has run.
- **M3 · `Info.plist` — no `ITSAppUsesNonExemptEncryption`.**
  - **Scenario:** every uploaded build waits in TestFlight under "Missing
    Compliance" until the owner answers the export questions by hand.
  - **Why it's not just a fix:** GoYo runs its own X25519/ChaCha20 encryption
    for Connect chat and voice notes, so the value is the owner's legal
    declaration, not an engineering default.

### Minor
- **m1 · `ios/Podfile:49` — `||=` silently skips the macro if a pod already
  set preprocessor definitions.**
  - **Scenario:** after a plugin upgrade, Bluetooth support is compiled out
    again with a green build.
  - **Fix:** append `PERMISSION_BLUETOOTH=1` instead of assigning only when
    the key is empty.

### Nit
- **N1 · `CODEBASE_MAP.md:56`:** the entitlements path lacks the
  `flutter_app/` prefix that the Podfile path on the same line has.
- **N2 · commit e4d9c7b body:** it says iOS kills the app if "either" the
  camera or the library opens without a purpose string. That is true for the
  camera only; image_picker's library picker (PHPicker, iOS 14+) needs no
  permission. Commit text only; history is not rewritten for it.

### Not a finding
- **macOS falls into the Android permission list in `meshPermissionsFor`.**
  permission_handler 12.0.3 has no macOS implementation (pubspec platforms:
  android, ios, web, windows), so no list would work there. No change.

## Outcomes

| # | Severity | Outcome |
|---|---|---|
| M1 | Major | **Fixed** in 063aa93, test first. `settledBleState`, a pure helper with 4 tests, waits up to 2 s for a real state and re-reads on timeout. RED (`settledBleState` undefined) → GREEN; the full suite is at **+1102**, analyze clean. |
| M2 | Major | **Deferred, owner sign-off 2026-10-20.** Pin the Xcode version that the first green Codemagic build used. |
| M3 | Major | **Deferred, owner sign-off 2026-10-20.** The owner answers the export questions once in App Store Connect on the first upload; then add the matching `ITSAppUsesNonExemptEncryption` to Info.plist. |
| m1 | Minor | **Fixed** in 00df3d3. The macro is appended rather than assigned, and a String value is wrapped first. No Ruby here, so the first real run is `pod install` on Codemagic. |
| N1 | Nit | **Fixed** in f244ce4. |
| N2 | Nit | Not fixed: commit text only. |

Critical findings: zero, so phase 7 may proceed.

## To check on the first TestFlight build (cannot be verified on Windows)

- Codemagic: pods resolve, signing applies to `ios/Runner.xcodeproj` only,
  the IPA uploads, and the `.symbols` artifacts appear.
- iPhone:
  - Sign in with Apple, including a full sign-up with "Hide My Email". That
    also needs the relay registration from the owner's step 5.
  - "Take photo" on the profile.
  - Picking a photo for a place.
  - Nearby Chat's first tap with Bluetooth on (M1).
  - iPhone ↔ Android Nearby Chat.
