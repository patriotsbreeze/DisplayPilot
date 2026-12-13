#!/usr/bin/env bash
# Builds a Developer ID-signed, notarized and stapled DisplayPilot DMG, and
# optionally publishes it as a GitHub Release.
#
# One-time setup (see README, "Releasing"):
#   1. A "Developer ID Application" certificate in your login keychain
#      (Xcode > Settings > Accounts > Manage Certificates > + ).
#   2. Notary credentials stored in the keychain under a profile name:
#        xcrun notarytool store-credentials DisplayPilot-notary \
#          --apple-id <you@example.com> --team-id <TEAMID>
#      (it prompts for an app-specific password from account.apple.com).
#
# Usage:
#   scripts/release.sh             # build, sign, notarize, staple -> build/DisplayPilot-<version>.dmg
#   scripts/release.sh --publish   # ...and create the GitHub Release v<version> with the DMG
#   scripts/release.sh --unsigned  # ad-hoc DMG for local testing (no notarization)
#
# Env: SIGN_IDENTITY (default: first "Developer ID Application" identity),
#      NOTARY_PROFILE (default: DisplayPilot-notary)
set -euo pipefail
cd "$(dirname "$0")/.."

PUBLISH=0; UNSIGNED=0
for arg in "$@"; do
  case "$arg" in
    --publish) PUBLISH=1 ;;
    --unsigned) UNSIGNED=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
NOTARY_PROFILE="${NOTARY_PROFILE:-DisplayPilot-notary}"
APP="build/DisplayPilot.app"
DMG="build/DisplayPilot-$VERSION.dmg"

if [[ $UNSIGNED == 1 ]]; then
  IDENTITY="-"
else
  IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)}"
  if [[ -z "$IDENTITY" ]]; then
    echo "No 'Developer ID Application' certificate found in the keychain." >&2
    echo "Create one in Xcode > Settings > Accounts > Manage Certificates, or run with --unsigned." >&2
    exit 1
  fi
  if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    echo "No notary credentials stored as '$NOTARY_PROFILE'. Run once:" >&2
    echo "  xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <apple id> --team-id <team id>" >&2
    exit 1
  fi
fi

echo "==> DisplayPilot $VERSION"
SIGN_IDENTITY="$IDENTITY" scripts/build-app.sh

notarize() {
  echo "==> Notarizing $1 (usually 1-5 minutes)"
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait
}

if [[ $UNSIGNED == 0 ]]; then
  # Notarize and staple the app itself, so it also opens offline once copied out of the DMG.
  ZIP="build/DisplayPilot-$VERSION.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  notarize "$ZIP"
  xcrun stapler staple "$APP"
  rm -f "$ZIP"
fi

echo "==> Building $DMG"
STAGE="$(mktemp -d)"
cleanup() { [[ -n "${STAGE:-}" && -d "$STAGE" ]] && rm -rf -- "$STAGE"; }
trap cleanup EXIT
ditto "$APP" "$STAGE/DisplayPilot.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "DisplayPilot $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null

if [[ $UNSIGNED == 0 ]]; then
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  echo "==> Gatekeeper check"
  spctl --assess --type open --context context:primary-signature -vv "$DMG"
  spctl --assess --type execute -vv "$APP"
fi

shasum -a 256 "$DMG" | tee "$DMG.sha256"

if [[ $PUBLISH == 1 ]]; then
  [[ $UNSIGNED == 0 ]] || { echo "Refusing to publish an unsigned build." >&2; exit 1; }
  echo "==> Publishing GitHub Release v$VERSION"
  gh release create "v$VERSION" "$DMG" "$DMG.sha256" \
    --title "DisplayPilot $VERSION" \
    --notes "Download **DisplayPilot-$VERSION.dmg**, open it and drag DisplayPilot to Applications. Signed with a Developer ID and notarized by Apple. Requires macOS 14 or later.

The \`dpctl\` command-line tool is inside the app: \`ln -s /Applications/DisplayPilot.app/Contents/MacOS/dpctl /usr/local/bin/dpctl\`" \
    --generate-notes
fi

echo "==> Done: $DMG"
