# iOS build on Codemagic — plan

Worktree `O:\GoYo App\.worktrees\ios-codemagic`, branch `feat/ios-codemagic`,
from `main` 892967a. Design: [design.md](design.md).

## Baseline (phase 2, before any change)

- `flutter analyze --no-fatal-infos` → **No issues found!**
- `flutter test` → **+1096: All tests passed!** (1m48s)

Run everything from `flutter_app/` unless a task says otherwise. Validators
available on this machine: Python `plistlib` (any Python), PyYAML 6.0.3 in
`backend/venv`. There is no Ruby and no Xcode, so the Podfile and pbxproj are
checked by structure only.

House rules for every task:
- Surgical diffs only. Never run `dart format` on an existing file, and never
  reformat or reorder lines you didn't need to touch.
- Never rewrite files through PowerShell `Get-Content`/`Set-Content`.
- Comments record *why*, at the density of the surrounding code.

---

### Task 1 — Nearby Chat asks iOS for its own Bluetooth permission (TDD)
- **Files:** `flutter_app/test/mesh_permissions_test.dart` (new),
  `flutter_app/lib/services/mesh_service.dart` (after `meshPowerFor`, line 33;
  call site in `enable()`, lines 246-250).
- **Change:**
  1. RED — create the test and run it; it must fail to compile
     (`meshPermissionsFor` undefined):
     ```dart
     import 'package:flutter/foundation.dart';
     import 'package:flutter_app/services/mesh_service.dart';
     import 'package:flutter_test/flutter_test.dart';
     import 'package:permission_handler/permission_handler.dart';

     void main() {
       test('iOS asks for its one Bluetooth permission', () {
         expect(meshPermissionsFor(TargetPlatform.iOS), [Permission.bluetooth],
             reason: 'the Android 12+ trio always answers permanentlyDenied '
                 'on iOS, so Nearby Chat could never start on an iPhone');
       });

       test('Android keeps the three Android 12+ Bluetooth permissions', () {
         expect(meshPermissionsFor(TargetPlatform.android), [
           Permission.bluetoothScan,
           Permission.bluetoothAdvertise,
           Permission.bluetoothConnect,
         ]);
       });
     }
     ```
  2. GREEN — below `meshPowerFor` (a pure top-level function, the idiom this
     file already uses for testable policy), add:
     ```dart

     /// The Bluetooth permissions [MeshService.enable] needs on [platform].
     /// Scan, advertise and connect exist only on Android 12+: on iOS,
     /// permission_handler has no strategy for them and answers
     /// permanentlyDenied without asking, so Nearby Chat could never start on
     /// an iPhone. iOS has one Bluetooth permission covering both radio roles,
     /// and it is compiled in only because ios/Podfile sets
     /// PERMISSION_BLUETOOTH=1.
     List<Permission> meshPermissionsFor(TargetPlatform platform) =>
         platform == TargetPlatform.iOS
             ? const [Permission.bluetooth]
             : const [
                 Permission.bluetoothScan,
                 Permission.bluetoothAdvertise,
                 Permission.bluetoothConnect,
               ];
     ```
     and in `enable()` replace the literal list with:
     ```dart
         // Always request Bluetooth permission when enabling.
         final results = await meshPermissionsFor(defaultTargetPlatform).request();
     ```
     (`flutter/foundation.dart` is already imported, so `TargetPlatform` and
     `defaultTargetPlatform` resolve.)
- **Verify:** `flutter test test/mesh_permissions_test.dart` → 2 pass; then
  `flutter analyze --no-fatal-infos` → no issues; then full `flutter test` →
  baseline count + 2, all pass.
- **Done when:** both tests pass, the full suite is green, and `git diff` shows
  only the new function, the call site and the new test file.
- **Commit:** `fix(flutter): ask iOS for its own Bluetooth permission in Nearby Chat`

### Task 2 — Camera and photo-library purpose strings in Info.plist
- **Files:** `flutter_app/ios/Runner/Info.plist`, inserted directly after the
  `NSFaceIDUsageDescription` `<string>` (line 38), with one tab of indentation
  like its neighbours.
- **Change:**
  ```xml
  	<key>NSCameraUsageDescription</key>
  	<string>GoYo uses the camera only when you choose to take a new profile photo.</string>
  	<key>NSPhotoLibraryUsageDescription</key>
  	<string>GoYo opens your photos only when you pick one to add to your profile, your Connect profile, or a place.</string>
  ```
- **Verify:**
  `python -c "import plistlib;d=plistlib.load(open('ios/Runner/Info.plist','rb'));print(d['NSCameraUsageDescription']);print(d['NSPhotoLibraryUsageDescription'])"`
  prints both strings.
- **Done when:** the plist parses and `git diff` shows exactly four added lines.
- **Commit:** `fix(ios): declare why GoYo uses the camera and photo library`

### Task 3 — Sign in with Apple entitlement
- **Files:** `flutter_app/ios/Runner/Runner.entitlements` (new);
  `flutter_app/ios/Runner.xcodeproj/project.pbxproj`, in the Runner target's
  three build configurations: Profile `249021D4217E4FDB00AE95B9` (~line 362),
  Debug `97C147061CF9000F007C117D` (~line 541), Release
  `97C147071CF9000F007C117D` (~line 563). Do **not** touch the RunnerTests
  configurations (`331C808…`).
- **Change:**
  - `Runner.entitlements`:
    ```xml
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    	<key>com.apple.developer.applesignin</key>
    	<array>
    		<string>Default</string>
    	</array>
    </dict>
    </plist>
    ```
  - In each of the three configs, after `CLANG_ENABLE_MODULES = YES;` (Xcode
    keeps keys alphabetical), add:
    `				CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements;`
    (four tabs, like its neighbours).
- **Verify:**
  - `python -c "import plistlib;print(plistlib.load(open('ios/Runner/Runner.entitlements','rb')))"`
    prints `{'com.apple.developer.applesignin': ['Default']}`.
  - `grep -c "CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements;" ios/Runner.xcodeproj/project.pbxproj`
    prints `3`.
  - `python -c "s=open('ios/Runner.xcodeproj/project.pbxproj').read();print(s.count('{'),s.count('}'))"`
    prints two equal numbers.
- **Done when:** all three checks pass and `git diff` on the pbxproj shows
  exactly three added lines.
- **Commit:** `feat(ios): sign the Runner with the Sign in with Apple entitlement`

### Task 4 — Podfile with the Bluetooth permission switched on
- **Files:** `flutter_app/ios/Podfile` (new), copied from
  `O:/flutter/packages/flutter_tools/templates/cocoapods/Podfile-ios`
  (Flutter 3.41.6, the version pinned everywhere).
- **Change:** two edits to the template, and nothing else:
  1. Replace its first two lines (`# Uncomment this line…` /
     `# platform :ios, '13.0'`) with:
     ```ruby
     # Matches IPHONEOS_DEPLOYMENT_TARGET in Runner.xcodeproj, and the Firebase
     # iOS SDK's own minimum.
     platform :ios, '15.0'
     ```
  2. Make `post_install` read:
     ```ruby
     post_install do |installer|
       installer.pods_project.targets.each do |target|
         flutter_additional_ios_build_settings(target)
         # permission_handler compiles every iOS permission out unless a macro
         # switches it on, and answers "denied" for the rest. Only Bluetooth is
         # asked for through it on iOS (MeshService, Nearby Chat). Notifications
         # are not: firebase_messaging asks iOS itself, and the one
         # Permission.notification read is reached only on Android.
         target.build_configurations.each do |config|
           config.build_settings['GCC_PREPROCESSOR_DEFINITIONS'] ||= [
             '$(inherited)',
             'PERMISSION_BLUETOOTH=1',
           ]
         end
       end
     end
     ```
- **Verify:**
  - `diff <(tr -d '\r' < O:/flutter/packages/flutter_tools/templates/cocoapods/Podfile-ios) <(tr -d '\r' < ios/Podfile)`
    shows only the two hunks above.
  - `grep -c "^\s*end\s*$" ios/Podfile` equals the number of `do` blocks plus
    `def` (structure check, since there is no Ruby here).
- **Done when:** the diff against the template is exactly the two intended
  hunks.
- **Commit:** `feat(ios): add a Podfile that enables permission_handler's Bluetooth permission`

### Task 5 — codemagic.yaml
- **Files:** `codemagic.yaml` (new, **repo root**; Codemagic reads it nowhere
  else).
- **Change:**
  ```yaml
  # Codemagic builds GoYo for iOS on its cloud Macs: nothing in this project's
  # toolchain is a Mac. Codemagic reads this file only from the repo root.
  #
  # Builds are manual (no `triggering` section). The free plan is 500 Mac
  # minutes a month, and a push to main should not spend them. Analyze and tests
  # don't run here either: ci-flutter.yml runs both on every push to main on
  # free Linux runners, so every Mac minute goes to the build itself.
  #
  # One-time setup lives in Codemagic and App Store Connect, not in this file:
  #   - an App Store Connect API key, added under Integrations as "GoYo ASC"
  #   - an Apple Distribution certificate and an App Store provisioning profile
  #     for com.goyonders.goyo, under Code signing identities
  workflows:
    ios-release:
      name: iOS release to TestFlight
      instance_type: mac_mini_m2
      # A hung build stops here instead of eating the month's free minutes.
      max_build_duration: 60
      working_directory: flutter_app
      integrations:
        app_store_connect: GoYo ASC
      environment:
        # Same Flutter as local dev and ci-flutter.yml; `stable` would drift.
        flutter: 3.41.6
        xcode: latest
        cocoapods: default
        ios_signing:
          distribution_type: app_store
          bundle_identifier: com.goyonders.goyo
      scripts:
        - name: Get packages
          script: flutter pub get
        - name: Apply the App Store signing profile
          script: xcode-project use-profiles
        - name: Build the signed IPA
          script: |
            # Version and build number come from pubspec.yaml, read exactly as
            # scripts/build-release.sh reads them for Android, so iOS +43 and
            # Android +43 are the same code. Apple refuses a second upload under
            # one number: bump pubspec to re-ship, as for Play.
            VERSION_LINE="$(grep -E '^version:' pubspec.yaml | awk '{print $2}')"
            VERSION_NAME="${VERSION_LINE%%+*}"
            VERSION_CODE="${VERSION_LINE##*+}"
            echo "GoYo iOS $VERSION_NAME (build $VERSION_CODE)"
            # Obfuscated like the Android release. The .symbols files are the
            # only way to read a stack trace from this build: download them
            # from the build's artifacts and archive them with release-symbols/.
            flutter build ipa --release \
              --build-name="$VERSION_NAME" \
              --build-number="$VERSION_CODE" \
              --obfuscate \
              --split-debug-info=build/ios/symbols \
              --dart-define=GOYO_APP_VERSION="${VERSION_NAME}+${VERSION_CODE}" \
              --export-options-plist=/Users/builder/export_options.plist
      # Artifact paths are relative to the clone, not to working_directory.
      artifacts:
        - flutter_app/build/ios/ipa/*.ipa
        - flutter_app/build/ios/symbols/*.symbols
        - /tmp/xcodebuild_logs/*.log
      publishing:
        app_store_connect:
          auth: integration
          # TestFlight only: sending a build to App Review stays a deliberate
          # click in App Store Connect.
          submit_to_testflight: true
          submit_to_app_store: false
  ```
- **Verify** (from the repo root):
  `"O:/GoYo App/backend/venv/Scripts/python.exe" -c "import yaml;w=yaml.safe_load(open('codemagic.yaml'))['workflows']['ios-release'];print(w['working_directory'],w['environment']['flutter'],w['environment']['ios_signing'],w['publishing']['app_store_connect'])"`
  prints `flutter_app 3.41.6 {...com.goyonders.goyo...} {...True...False}`.
  The version parse runs locally: `cd flutter_app && VERSION_LINE="$(grep -E '^version:' pubspec.yaml | awk '{print $2}')"; echo "${VERSION_LINE%%+*} ${VERSION_LINE##*+}"`
  prints `1.0.0 43`.
- **Done when:** the YAML parses to that shape, and the version parse matches
  pubspec.
- **Commit:** `ci(ios): build and upload the iOS app to TestFlight on Codemagic`

### Task 6 — Record the iOS build in CODEBASE_MAP.md
- **Files:** `CODEBASE_MAP.md`, the "How to run" list, directly after the
  `Release build:` bullet (line 49-51).
- **Change:** add one bullet:
  ```markdown
  - iOS release build: **`codemagic.yaml`** (repo root), workflow `ios-release`,
    started by hand in Codemagic: it builds on Codemagic's Macs with the same
    `--obfuscate`, `--split-debug-info` and version flags, and uploads to
    TestFlight only. The iOS-only settings live in `flutter_app/ios/Podfile`
    (permission_handler macros) and `ios/Runner/Runner.entitlements` (Sign in
    with Apple).
  ```
- **Verify:** `git diff --stat CODEBASE_MAP.md` → 6 insertions, 0 deletions.
- **Done when:** the bullet sits under "How to run" and nothing else changed.
- **Commit:** `docs(map): record the Codemagic iOS build`

---

Task order: 1 is the only behavioural change and goes first (TDD). Tasks 2–5
touch disjoint files and are config only. Task 6 documents them all. The tree
compiles after every task, because Tasks 2–5 never reach the Dart compiler.
