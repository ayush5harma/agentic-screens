#!/usr/bin/env bash
# Build AgenticScreens.app: a release build of the agentic-screens CLI (which
# is also the per-session helper) inside an LSUIElement app bundle, signed.
#
#   scripts/build-app.sh            -> dist/AgenticScreens.app (arm64)
#
# Environment:
#   AGENTIC_SCREENS_CODESIGN_IDENTITY  signing identity (default "-": ad-hoc).
#       Screen Recording and Accessibility grants are keyed to the signature;
#       an ad-hoc signature changes with every build, so grants given to the
#       app itself (AGENTIC_SCREENS_RESPONSIBLE=self) must be given again
#       after each rebuild. A stable identity keeps them.
#   AGENTIC_SCREENS_UNIVERSAL=1        build arm64 + x86_64
#   AGENTIC_SCREENS_DIST               output directory (default ./dist)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=0.1.0
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
IDENTITY="${AGENTIC_SCREENS_CODESIGN_IDENTITY:--}"
DIST="${AGENTIC_SCREENS_DIST:-$PWD/dist}"
APP="$DIST/AgenticScreens.app"

arch_flags=(--arch arm64)
[ "${AGENTIC_SCREENS_UNIVERSAL:-0}" = 1 ] && arch_flags=(--arch arm64 --arch x86_64)

swift build -c release "${arch_flags[@]}"
BIN_DIR=$(swift build -c release "${arch_flags[@]}" --show-bin-path)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/agentic-screens" "$APP/Contents/MacOS/agentic-screens"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
cp LICENSE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

codesign --force --options runtime --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=1 "$APP" 2>&1 | sed 's/^/codesign: /'
echo "built $APP ($VERSION build $BUILD, $(lipo -archs "$APP/Contents/MacOS/agentic-screens"), signed: $IDENTITY)"
