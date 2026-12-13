#!/usr/bin/env bash
# Builds DisplayPilot.app (and the dpctl CLI) into ./build.
#
#   scripts/build-app.sh            # release build
#   scripts/build-app.sh --debug    # debug build
#   SIGN_IDENTITY="Developer ID Application: ..." scripts/build-app.sh
set -euo pipefail

cd "$(dirname "$0")/.."
CONFIG=release
[[ "${1:-}" == "--debug" ]] && CONFIG=debug

echo "==> Building ($CONFIG)"
swift build -c "$CONFIG" --product DisplayPilot
swift build -c "$CONFIG" --product dpctl
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="build/DisplayPilot.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/DisplayPilot" "$APP/Contents/MacOS/DisplayPilot"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/" || true
cp "$BIN_DIR/dpctl" build/dpctl
# The CLI also ships inside the app so a downloaded copy has it too.
cp "$BIN_DIR/dpctl" "$APP/Contents/MacOS/dpctl"

# Ad-hoc signing by default. macOS ties privacy permissions (Accessibility,
# Screen Recording) to the signature, so with ad-hoc signing you may need to
# re-grant them after rebuilding.
IDENTITY="${SIGN_IDENTITY:--}"
SIGN_FLAGS=(--force --options runtime --sign "$IDENTITY")
# Notarization requires a secure timestamp (not available for ad-hoc signing).
[[ "$IDENTITY" != "-" ]] && SIGN_FLAGS+=(--timestamp)
echo "==> Signing with identity: $IDENTITY"
codesign "${SIGN_FLAGS[@]}" build/dpctl
codesign "${SIGN_FLAGS[@]}" "$APP/Contents/MacOS/dpctl"
codesign "${SIGN_FLAGS[@]}" "$APP"

echo "==> Done"
echo "    App: $APP"
echo "    CLI: build/dpctl"
echo "Install: cp -R $APP /Applications/"
