# Photo crop + Connect lock off by default — design

Phases 1 and 3 are stood in for by the plan the owner approved on 2026-10-21
(`~/.claude/plans/1-on-ios-it-asking-harmonic-thacker.md`, section "PR C"). This
file records the parts of it this branch builds, and the decisions made while
building it.

## Problem

Owner items 2 and 3.

- **2. No crop step.** Profile and Connect photos go up exactly as picked: no
  framing, no EXIF rotation (the backend never applies it, so a portrait shot
  from some cameras lands sideways), HEIC straight to a server that accepts only
  JPEG/PNG/GIF/WebP, and nothing capping size below the 8 MB limit. Profile's
  upload also swallowed every failure (`catch (_) {}`, non-200 ignored), so a
  rejected photo just never appeared.
- **3. The Connect lock is on before a profile exists.** The gate defaults on (a
  missing key reads as on), and opening the Connect tab prompts for a
  fingerprint every time, including for someone who has not made a traveller
  card yet and has nothing to protect.

## Approach

**Crop.** `image_cropper ^12.2.1` (uCrop on Android, TOCropViewController on
iOS; 13.0.0 is too new). One service, `lib/services/photo_crop.dart`:
`PhotoCrop.pick(source:, shape:)` picks, crops, returns JPEG bytes or null on a
cancel at either step. Two shapes: **avatar** 1:1 with a circle overlay, at most
1080 px; **card** 3:4 portrait, at most 1200×1600, quality 85. The Connect deck
card fills the deck (about 0.54–0.72 width/height) and the hero is a 260 px
strip, so 3:4 is the compromise that frames well in both. Re-encoding through
the cropper is what fixes EXIF rotation and turns HEIC and GIF into a still
JPEG. Cropping is skipped on web (no native cropper). Seams for both steps are
`@visibleForTesting`.

**Lock.** The gate becomes three-state. A missing key, or a read that failed,
is **undecided**: still locked in memory (the safe answer), but nobody prompts.
`settleGateDefault(hasProfile:)` decides it once: '1' when a profile exists (an
existing user keeps the lock and is prompted once), '0' when none does (new
users start off). It never overwrites a stored choice, and after a failed read
it sets memory only. `ConnectPage._fetchMyProfile` settles it (200 → true and
prompt if told to, 404 → false, failure → nothing); `_challengeForConnect`
returns early while undecided; the create form hides the switch.

Rejected: a server-side lock flag (the right long-term answer for a second
device, but a backend change and out of this PR's scope); keeping the old
default-on and only hiding the prompt (a new user's card would still show the
lock on with nothing to lock).

## Scope

In: the two items above, the uCrop manifest entry, visible upload errors on
Profile, tests. Out: `ios/Runner/Info.plist` (open PR #29 edits it; the photo
and camera purpose strings already exist), the nav bar, `NearbyMeshPage` (PR A
rewrites it; it stays constructed with no arguments), any backend change.

## Touched surfaces

flutter_app only: `pubspec.yaml`/`.lock`, `android/app/src/main/AndroidManifest.xml`,
new `lib/services/photo_crop.dart`, `lib/profile_page.dart`, `lib/connect_page.dart`,
`lib/services/connect_crypto.dart`, `lib/main.dart` (`_challengeForConnect` only),
new `test/photo_crop_test.dart`, `test/connect_gate_default_test.dart`.

## Data & API changes

None on the server. Profile now uploads `avatar.jpg` (JPEG) to the existing
`/api/app/user/profile-image`. The secure-storage key `goyo_connect_gate_<account>`
gains a meaning for "absent": undecided, rather than on.

## Risks & unknowns

- **A second device starts locked** for an existing profile, because the choice
  lives only in that device's keystore. Known limitation until the choice is
  stored server-side.
- R8 could strip uCrop in a release build; checked with a local release APK.
- On iOS the circle overlay may leave black corners in the output; to check on
  TestFlight (if it does, use a 1:1 rectangle on iOS).
