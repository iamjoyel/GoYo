#!/usr/bin/env bash
# Build the Play release bundle.
#
# Exists so a release can never be built without its debug symbols. Release
# builds are obfuscated, so a crash report is unreadable without the .symbols
# file from the SAME build — and `--split-debug-info` defaulting into
# flutter_app/build/ would put them somewhere `flutter clean` deletes. This
# writes them to release-symbols/<version>+<code>/ instead. Builds +1..+13 are
# committed; from +14 the directory is gitignored (too large for git), so each
# new one has to be archived off-machine.
#
# Usage:  scripts/build-release.sh [--clean]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/flutter_app"

# version: 1.0.0+1  ->  name 1.0.0, code 1
VERSION_LINE="$(grep -E '^version:' "$APP/pubspec.yaml" | awk '{print $2}')"
VERSION_NAME="${VERSION_LINE%%+*}"
VERSION_CODE="${VERSION_LINE##*+}"
SYMBOLS="$ROOT/release-symbols/${VERSION_NAME}+${VERSION_CODE}"

echo "GoYo release build"
echo "  version : $VERSION_NAME (code $VERSION_CODE)"
echo "  symbols : $SYMBOLS"

if [ ! -f "$APP/android/key.properties" ]; then
  echo "ERROR: android/key.properties is missing." >&2
  echo "Without it the release falls back to DEBUG signing and Play will" >&2
  echo "reject the upload. Nothing is built." >&2
  exit 1
fi

# Refuse to silently overwrite symbols for a build that may already be live.
if [ -d "$SYMBOLS" ] && [ -n "$(ls -A "$SYMBOLS" 2>/dev/null)" ]; then
  echo
  echo "WARNING: symbols already exist for ${VERSION_NAME}+${VERSION_CODE}."
  echo "If that build was uploaded, bump the version in pubspec.yaml instead —"
  echo "overwriting these makes its crash reports unreadable."
  read -r -p "Overwrite anyway? [y/N] " reply
  [ "$reply" = "y" ] || [ "$reply" = "Y" ] || { echo "Aborted."; exit 1; }
fi

cd "$APP"
if [ "${1:-}" = "--clean" ]; then
  echo "==> flutter clean"
  flutter clean
  flutter pub get
fi

echo "==> analyze"
flutter analyze
echo "==> test"
flutter test

mkdir -p "$SYMBOLS"
echo "==> build appbundle"
flutter build appbundle --release \
  --obfuscate \
  --split-debug-info="$SYMBOLS" \
  --dart-define=GOYO_APP_VERSION="${VERSION_NAME}+${VERSION_CODE}"

AAB="$APP/build/app/outputs/bundle/release/app-release.aab"
echo
echo "Built: $AAB"
ls -la "$AAB"
echo "Symbols written to: $SYMBOLS"
ls -la "$SYMBOLS"
echo
echo "Archive release-symbols/${VERSION_NAME}+${VERSION_CODE}/ off-machine before uploading"
echo "(it is gitignored, so committing it does nothing)."
