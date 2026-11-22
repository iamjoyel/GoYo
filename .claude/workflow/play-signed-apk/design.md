# GitHub release APK — design

## Problem

`cd.yml` builds `flutter build apk --release` on a `v*` tag and attaches it to a GitHub Release.
CI has no `key.properties`, so `build.gradle.kts` silently signs that "release" with the debug key.
Anyone who installed GoYo from Google Play and then tried the GitHub APK would get "App not
installed" (signature mismatch), and anyone who installed the GitHub APK could never take a Play
update. Supplying the upload key to CI would not fix it either: Play re-signs every install with
its own app-signing key, which differs from the upload key.

Checked 2026-11-21: the repo has **no tags, no releases and no `cd.yml` runs**, so no debug-signed
APK was ever published. This is a fix before first use, not a clean-up.

## Approach

The only APK that can update a Play installation is one signed with Play's app-signing key, and
only Play holds that key. So the release workflow stops building an APK and instead publishes the
**Play-signed universal APK** the owner downloads from Play Console (App bundle explorer › the
version › Downloads › Signed, universal APK), after checking it.

Mechanism — **draft release + tag push**:

1. The owner creates a *draft* GitHub release for tag `v<name>+<code>` (e.g. `v1.0.2+50`) and
   attaches the universal APK to it. A draft is invisible to the public.
2. The owner pushes the tag. `cd.yml` builds the two web bundles (unchanged), then the one job that
   may write:
   - finds the draft for this tag (fails if there is none, or it is already published);
   - requires exactly one `.apk` asset and downloads it;
   - runs `scripts/verify-play-apk.sh` with build-tools `aapt2` and `apksigner`: application id
     `com.goyonders.goyo`, versionCode and versionName equal to the tag *and* to `pubspec.yaml` at
     the tagged commit, a valid signature with exactly one signer whose SHA-256 equals the
     repository variable `PLAY_APP_SIGNING_SHA256`, and not debuggable;
   - only then uploads the web bundles to the draft and publishes it.
   Any failure leaves the draft a draft: nothing is published. Re-running the workflow after fixing
   the draft is safe.

Rejected:
- *`workflow_dispatch` with an APK URL input* — Play Console downloads need the owner's Google
  sign-in; a URL input would mean hosting the APK somewhere public first.
- *Upload key as a CI secret* — still the wrong key (Play app signing), and it would put the one
  unrecoverable secret on GitHub.
- *Keep building the APK in CI, just fail it* — the artifact could never be the right one.

`softprops/action-gh-release` is dropped: it does not reliably update an existing draft, and the
preinstalled `gh` CLI does every step (one fewer third-party action, audit #26). The other actions
stay SHA-pinned.

**Gradle fallback made loud.** In `build.gradle.kts`, when `key.properties` is absent:
- with `CI=true` (GitHub Actions and Codemagic both set it), `preReleaseBuild` fails with a message
  saying why, so no CI can produce a debug-signed release artifact again;
- locally, release builds still work but get `versionNameSuffix = "-debugsigned"` (visible in the
  manifest and Android's App info) and a build-log warning.
Debug builds (`ci-flutter.yml`'s `flutter build apk --debug`) are untouched; Codemagic builds iOS
only, so Gradle never runs there.

## Scope

In: `cd.yml`, `scripts/verify-play-apk.sh` + its test, the signing block of `build.gradle.kts`,
a verifier test step in `ci-flutter.yml`.
Out: building or uploading anything to Play; setting the repository variable; tags; releases.

## Touched surfaces

- `.github/workflows/cd.yml`
- `.github/workflows/ci-flutter.yml` (runs the verifier test against the debug APK it already builds)
- `scripts/verify-play-apk.sh`, `scripts/test-verify-play-apk.sh`
- `flutter_app/android/app/build.gradle.kts`

## Data & API changes

None. New repository variable `PLAY_APP_SIGNING_SHA256` (owner sets it; never invented here).
Tag format becomes `v<versionName>+<versionCode>`.

## Risks & unknowns

- `gh release view <tag>` must find drafts with the job's token (it falls back to listing
  releases; the release job has `contents: write`, which can see drafts).
- If Play ever rotates the app-signing key, the APK carries a lineage; the check expects one signer
  and the variable must be updated to the new certificate.
- GitHub may rename an asset containing `+`; the workflow does not care about the asset name.
