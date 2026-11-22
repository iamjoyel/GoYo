#!/usr/bin/env bash
# Tests for verify-play-apk.sh, the gate in cd.yml that stops a GitHub release
# from publishing any APK but the Play-signed one.
#
# Usage:  scripts/test-verify-play-apk.sh <debug.apk> <version-name> <version-code>
#
# The debug APK is what `flutter build apk --debug` makes (ci-flutter.yml builds
# one). It is the real-world wrong artifact: right id and version, wrong key.
# Needs the same tools as the verifier (Android build-tools + Java 11+).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERIFY="$HERE/verify-play-apk.sh"
DEBUG_APK="${1:?usage: $0 <debug.apk> <version-name> <version-code>}"
NAME="${2:?version name}"
CODE="${3:?version code}"
[ -f "$DEBUG_APK" ] || { echo "no such APK: $DEBUG_APK" >&2; exit 2; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# 64 hex digits that are no one's certificate.
NOT_PLAY="0000000000000000000000000000000000000000000000000000000000000000"

failures=0
# expect_fail <label> <text the output must contain> -- <verifier args...>
expect_fail() {
  local label="$1" want="$2"; shift 3
  local out status
  out="$(bash "$VERIFY" "$@" 2>&1)"; status=$?
  if [ "$status" -ne 0 ] && grep -qF -- "$want" <<<"$out"; then
    echo "ok   - $label"
  else
    echo "FAIL - $label (exit $status, wanted output containing: $want)"
    sed 's/^/       | /' <<<"$out"
    failures=$((failures + 1))
  fi
}

# A file that only claims to be an APK.
printf 'not an apk\n' > "$TMP/fake.apk"
expect_fail "fake APK is refused" "not a readable APK" -- \
  "$TMP/fake.apk" "$NAME" "$CODE" "$NOT_PLAY"

expect_fail "missing APK is refused" "APK not found" -- \
  "$TMP/missing.apk" "$NAME" "$CODE" "$NOT_PLAY"

expect_fail "empty fingerprint is refused" "PLAY_APP_SIGNING_SHA256" -- \
  "$DEBUG_APK" "$NAME" "$CODE" ""

expect_fail "malformed fingerprint is refused" "64 hex digits" -- \
  "$DEBUG_APK" "$NAME" "$CODE" "ab:cd"

# The case the fix is for: right app, right version, debug key.
expect_fail "debug-signed APK fails the fingerprint check" "signing certificate does not match" -- \
  "$DEBUG_APK" "$NAME" "$CODE" "$NOT_PLAY"

expect_fail "wrong version code is refused" "versionCode" -- \
  "$DEBUG_APK" "$NAME" "$((CODE + 1))" "$NOT_PLAY"

expect_fail "wrong version name is refused" "versionName" -- \
  "$DEBUG_APK" "9.9.9" "$CODE" "$NOT_PLAY"

# Fed the debug key's own fingerprint (in colon form, as Play Console shows
# it), every identity check passes and only the debuggable check is left to
# fail: proof the checks above accept a correct value rather than rejecting
# everything.
DEBUG_SHA="$(bash "$VERIFY" --print-cert-sha256 "$DEBUG_APK")" || {
  echo "FAIL - could not read the debug APK's certificate"; exit 1; }
COLON_SHA="$(sed 's/../&:/g; s/:$//' <<<"$DEBUG_SHA" | tr 'a-f' 'A-F')"
expect_fail "matching certificate passes, debuggable APK still refused" "debuggable" -- \
  "$DEBUG_APK" "$NAME" "$CODE" "$COLON_SHA"
out="$(bash "$VERIFY" "$DEBUG_APK" "$NAME" "$CODE" "$COLON_SHA" 2>&1)"
if grep -qF "ok: signing certificate" <<<"$out"; then
  echo "ok   - colon-form fingerprint is accepted"
else
  echo "FAIL - colon-form fingerprint is accepted"; sed 's/^/       | /' <<<"$out"
  failures=$((failures + 1))
fi

if [ "$failures" -ne 0 ]; then
  echo "$failures test(s) failed"; exit 1
fi
echo "all verify-play-apk tests passed"
