# iOS build on Codemagic — design

## Problem

GoYo is live on Google Play but has never been compiled for iOS: there is no
Podfile, no entitlements file and no CI config for an Apple build. The owner has
no Mac, so the App Store build has to come from Codemagic's cloud Macs. As the
repo stands, even a successful build would fail a reviewer on three common
paths:

- **"Take photo" on the profile screen kills the app.** `profile_page.dart:319`
  opens the camera, and `Info.plist` has no `NSCameraUsageDescription`. iOS
  terminates an app that touches the camera without one, and Apple's upload
  check rejects binaries that reference protected APIs without a purpose string.
- **Sign in with Apple fails on a real iPhone.** The code and the backend are
  ready (`auth_service.dart:234`, `main.py` `/api/auth/apple`), but the Runner
  target has no `com.apple.developer.applesignin` entitlement.
- **Nearby Chat can never start.** `MeshService.enable()` requests
  `bluetoothScan`, `bluetoothAdvertise` and `bluetoothConnect`. These are
  Android 12+ permissions (permission_handler_platform_interface 4.4.0
  `permissions.dart:269-287`). On iOS they fall to `UnknownPermissionStrategy`,
  whose `requestPermission` always answers `PermissionStatusPermanentlyDenied`,
  so the user always sees "Bluetooth blocked — enable it in Settings".
  Separately, permission_handler_apple 9.5.0 compiles every iOS permission out
  unless a `PERMISSION_*=1` macro switches it on (`PermissionHandlerEnums.h`,
  every default is `0`).

## Approach

1. **`codemagic.yaml` at the repo root**, which is where Codemagic requires it.
   - One workflow, `ios-release`, with `working_directory: flutter_app`,
     `instance_type: mac_mini_m2` (the free-plan machine) and Flutter pinned to
     **3.41.6**, the same version as local dev and `ci-flutter.yml`.
   - **Signing:** `integrations: app_store_connect: GoYo ASC` (the key name the
     owner gives in Codemagic) plus
     `ios_signing: {distribution_type: app_store, bundle_identifier: com.goyonders.goyo}`,
     then `xcode-project use-profiles`.
   - **Version:** the build name and number come from `pubspec.yaml`, parsed the
     same way as `scripts/build-release.sh` (owner's choice: iOS +43 is the same
     code as Android +43).
   - **Build flags match the Android release:** `--obfuscate`,
     `--split-debug-info`, and `--dart-define=GOYO_APP_VERSION=<name>+<code>`
     (read by `telemetry_service.dart:44`).
   - **Artifacts:** the IPA, the Dart symbol files and the xcodebuild logs.
   - **Publishing:** TestFlight only (`submit_to_testflight: true`,
     `submit_to_app_store: false`). Submitting for review stays a deliberate
     click in App Store Connect.
   - **Manual builds only.** There is no `triggering` section, so pushes don't
     burn the 500 free minutes.
   - **No analyze or test step on Codemagic.** `ci-flutter.yml` already runs both
     on every push to `main` on free Linux runners, so the Mac minutes go to
     the build alone.
2. **`ios/Podfile`**: Flutter 3.41.6's own `templates/cocoapods/Podfile-ios`,
   unchanged except for two lines:
   - `platform :ios, '15.0'`, matching `IPHONEOS_DEPLOYMENT_TARGET` in the
     pbxproj and the Firebase iOS SDK's minimum.
   - `PERMISSION_BLUETOOTH=1` added to `GCC_PREPROCESSOR_DEFINITIONS` in
     `post_install`, the documented way to enable a permission_handler
     permission.
   - Not `PERMISSION_NOTIFICATIONS`: the only `Permission.notification` read
     (`PushService.blockedBySystem`) is reached solely on Android
     (`notification_settings_page.dart:79-83`), and firebase_messaging asks iOS
     for notification permission itself.
   - The Pods `#include?` lines are not hand-added to `Debug.xcconfig` and
     `Release.xcconfig`. Flutter adds them on the Mac whenever a Podfile exists
     (`cocoapods.dart` `setupPodfile` → `addPodsDependencyToFlutterXcconfig`).
3. **`ios/Runner/Runner.entitlements`** declares
   `com.apple.developer.applesignin = [Default]`. Its path goes in as
   `CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements` in the Runner target's
   Debug, Release and Profile build configurations. There is no
   navigator/file-reference entry: the build doesn't need one, and leaving it
   out avoids hand-minting pbxproj UUIDs.
4. **`Info.plist`** gains `NSCameraUsageDescription` (profile photo) and
   `NSPhotoLibraryUsageDescription` (photos picked for the profile, the Connect
   profile, a suggested place or a visit). Both are worded in the existing
   "GoYo uses … only when …" voice. image_picker uses PHPicker on iOS 14+, so
   no library prompt normally appears, but Apple's scanner still sees the API.
5. **`MeshService.requiredPermissions`**, a `@visibleForTesting` static getter
   keyed on `defaultTargetPlatform`. It is the same seam as
   `AuthConfig.platformClientId`, and `auth_flow_test.dart` already tests that
   pattern with `debugDefaultTargetPlatformOverride`.
   - iOS → `[Permission.bluetooth]`.
   - Every other platform → today's three permissions, unchanged.
   - `enable()` requests whatever the getter returns.

Rejected alternatives:

- **Codemagic Workflow Editor (UI-only config):** not versioned, and it can't be
  reviewed in a PR.
- **Build number from TestFlight latest + 1:** the owner chose to keep iOS and
  Android numbers equal.
- **Dropping permission_handler on iOS and relying on bluetooth_low_energy's
  implicit prompt:** a denial would then surface as a powered-off state and
  show "Turn on Bluetooth" instead of "enable it in Settings".
- **Enabling Swift Package Manager:** it isn't on by default in 3.41.6
  (`features.dart:207`), and CocoaPods is the tested path for every plugin here.

## Scope

**In scope:** the seven files under Touched surfaces.

**Explicitly out of scope:**

- **iOS push.** This needs a Firebase iOS app, `GoogleService-Info.plist`, an
  APNs key, `aps-environment` and the remote-notification background mode. Push
  already degrades to off when the plist is missing.
- **Sign in with Apple token revocation on account delete.** It needs a key
  from the owner's Apple account first.
- **App Store listing text and screenshots.**
- **iPad-specific layout work.** The owner keeps iPhone + iPad
  (`TARGETED_DEVICE_FAMILY = "1,2"` unchanged).
- **A file reference for the entitlements in the Xcode navigator.**

## Touched surfaces

- **Repo root:** `codemagic.yaml` (new).
- **flutter_app:**
  - `ios/Podfile` (new)
  - `ios/Runner/Runner.entitlements` (new)
  - `ios/Runner.xcodeproj/project.pbxproj` (3 added lines)
  - `ios/Runner/Info.plist` (2 keys)
  - `lib/services/mesh_service.dart` (permission list)
  - `test/mesh_permissions_test.dart` (new)
- **backend, admin_dashboard, website:** untouched.

## Data & API changes

None: no endpoints, models or migrations.

## Risks & unknowns

- **Nothing here can be compiled on Windows.** The first Codemagic build is the
  real test.
  - Likely first-build failures are pod resolution, a plugin's iOS minimum
    version, or a signing/profile mismatch.
  - Each attempt costs roughly 10–20 of the 500 free minutes.
  - Verification on Windows covers only YAML/plist well-formedness, pbxproj
    brace balance, and the Dart test plus the full suite.
- **Apple's upload check may name more missing purpose strings.** For example,
  geolocator compiles the "always" location API, though GoYo only asks for
  when-in-use. Fix from Apple's email rather than guess and over-declare.
- **The entitlement must match the App ID's capabilities.** If Sign In with
  Apple isn't ticked on the App ID (owner's step 4), the profile lacks it and
  signing fails, but with an explicit error.
- **Duplicate build numbers are refused.** Apple rejects a re-upload under the
  same build number, so re-shipping the same code needs a pubspec bump, as Play
  does. Once 1.0.0 is live on the App Store, every App Store update also needs a
  new version *name* (1.0.1, …), which Android never required.
- **iPhone ↔ Android Nearby Chat is unverified.** The fix gets an iPhone past
  the permission gate. Whether bluetooth_low_energy's iOS central/peripheral
  roles interoperate with the Android mesh needs two real devices on
  TestFlight.
- **Symbols live only as Codemagic artifacts.** The owner has to download and
  archive them per build, like `release-symbols/` for Android, or obfuscated
  stack traces become unreadable.
