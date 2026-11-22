#!/usr/bin/env bash
# Check that an APK is the Play-signed GoYo build for one exact version, before
# cd.yml publishes it on a GitHub release.
#
# Only Google Play holds GoYo's app-signing key (Play App Signing), so the only
# APK that can update a Play installation is the "Signed, universal APK" Play
# Console offers for each release. A debug- or upload-key-signed APK installs
# beside nothing and updates nothing, so this refuses anything else.
#
# Usage:
#   scripts/verify-play-apk.sh <apk> <version-name> <version-code> <expected-sha256>
#   scripts/verify-play-apk.sh --print-cert-sha256 <apk>
#
# <expected-sha256> is the Play app-signing certificate's SHA-256, with or
# without colons, any case (cd.yml passes the PLAY_APP_SIGNING_SHA256 variable).
#
# Tools come from Android build-tools: $BUILD_TOOLS if set, else version
# $BUILD_TOOLS_VERSION (default: the newest) under $ANDROID_HOME (or
# $ANDROID_SDK_ROOT). CI pins 36.1.0: 37.0.0's apksigner prints certificates
# in a form this parser did not recognise. apksigner needs Java 11+:
# $JAVA_HOME/bin/java if set, else `java`.
set -euo pipefail

APP_ID="com.goyonders.goyo"

die() { echo "verify-play-apk: $*" >&2; exit 1; }

find_tools() {
  local bt="${BUILD_TOOLS:-}"
  if [ -z "$bt" ]; then
    local sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
    [ -n "$sdk" ] && [ -d "$sdk/build-tools" ] \
      || die "no Android SDK: set ANDROID_HOME or BUILD_TOOLS"
    local version="${BUILD_TOOLS_VERSION:-}"
    [ -n "$version" ] || version="$(ls "$sdk/build-tools" | sort -V | tail -n 1)"
    [ -n "$version" ] || die "no build-tools installed under $sdk"
    bt="$sdk/build-tools/$version"
    [ -d "$bt" ] || die "build-tools $version is not installed under $sdk"
  fi
  AAPT2="$bt/aapt2"
  [ -x "$AAPT2" ] || AAPT2="$bt/aapt2.exe"
  [ -x "$AAPT2" ] || die "aapt2 not found in $bt"
  APKSIGNER_JAR="$bt/lib/apksigner.jar"
  [ -f "$APKSIGNER_JAR" ] || die "apksigner.jar not found in $bt/lib"
  JAVA="java"
  if [ -n "${JAVA_HOME:-}" ]; then JAVA="$JAVA_HOME/bin/java"; fi
}

# Prints the single signer's certificate SHA-256 (lowercase hex). Fails on a
# bad signature, an unreadable file, or more than one distinct signer (a key
# rotation lineage would need the variable updated deliberately, not guessed).
cert_sha256() {
  local apk="$1" out digests
  out="$("$JAVA" -jar "$APKSIGNER_JAR" verify --print-certs "$apk" 2>&1)" \
    || { echo "$out" >&2; die "apksigner rejected $apk: not a readable APK or the signature is invalid"; }
  digests="$(tr -d '\r' <<<"$out" \
    | sed -n 's/^Signer.* certificate SHA-256 digest: *\([0-9a-fA-F]*\)$/\1/p' \
    | tr 'A-F' 'a-f' | sort -u)"
  [ -n "$digests" ] || { echo "$out" >&2; die "apksigner printed no certificate digest for $apk (output above; its format may have changed)"; }
  [ "$(wc -l <<<"$digests")" -eq 1 ] || die "more than one signing certificate in $apk: $(tr '\n' ' ' <<<"$digests")"
  echo "$digests"
}

if [ "${1:-}" = "--print-cert-sha256" ]; then
  [ -f "${2:-}" ] || die "APK not found: ${2:-}"
  find_tools
  cert_sha256 "$2"
  exit 0
fi

[ "$#" -eq 4 ] || die "usage: $0 <apk> <version-name> <version-code> <expected-sha256>"
APK="$1" WANT_NAME="$2" WANT_CODE="$3" WANT_SHA="$4"

[ -f "$APK" ] || die "APK not found: $APK"
[ -n "$WANT_SHA" ] || die "no expected fingerprint: set the PLAY_APP_SIGNING_SHA256 repository variable (Play Console > Setup > App signing > App signing key certificate > SHA-256)"
WANT_SHA="$(tr -d ': \r\n' <<<"$WANT_SHA" | tr 'A-F' 'a-f')"
[[ "$WANT_SHA" =~ ^[0-9a-f]{64}$ ]] || die "expected fingerprint must be 64 hex digits (colons allowed), got: $4"
[[ "$WANT_CODE" =~ ^[0-9]+$ ]] || die "version code must be a number, got: $WANT_CODE"

find_tools

badging="$("$AAPT2" dump badging "$APK" 2>&1 | tr -d '\r')" \
  || { echo "$badging" >&2; die "aapt2 could not read $APK: not a readable APK"; }
pkg_line="$(grep -m1 '^package:' <<<"$badging")" || die "no package line in $APK: not a readable APK"
field() { sed -n "s/.* $1='\([^']*\)'.*/\1/p" <<<" $pkg_line"; }
got_id="$(field name)" got_code="$(field versionCode)" got_name="$(field versionName)"

[ "$got_id" = "$APP_ID" ] || die "application id is '$got_id', expected '$APP_ID'"
echo "ok: application id $got_id"
[ "$got_code" = "$WANT_CODE" ] || die "versionCode is '$got_code', expected '$WANT_CODE'"
echo "ok: versionCode $got_code"
[ "$got_name" = "$WANT_NAME" ] || die "versionName is '$got_name', expected '$WANT_NAME'"
echo "ok: versionName $got_name"

got_sha="$(cert_sha256 "$APK")"
[ "$got_sha" = "$WANT_SHA" ] || die "signing certificate does not match Play app signing: APK is signed by $got_sha, expected $WANT_SHA (a debug or upload-key build cannot update Play installs)"
echo "ok: signing certificate $got_sha"

! grep -q '^application-debuggable' <<<"$badging" || die "APK is debuggable: not a store build"
echo "ok: not debuggable"
echo "verified: $APP_ID $got_name ($got_code), Play-signed"
