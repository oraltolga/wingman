#!/usr/bin/env bash
# Build a distributable Wingman DMG (with optional Developer ID signing and notarization).
# Usage:
#   ./scripts/make-dmg.sh
#   SIGN_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE="wingman-notary" ./scripts/make-dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.1.0}"
OUT_DIR="${OUT_DIR:-$(cd ../.. && pwd)/dist}"
SIGN_ID="${SIGN_ID:-Wingman Local}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/wingman-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$OUT_DIR"
DEST="$STAGE" BUNDLE_SERVICE=1 SIGN_ID="$SIGN_ID" SKIP_WIDGET="${SKIP_WIDGET:-0}" ./scripts/make-app.sh >/dev/null
ln -s /Applications "$STAGE/Applications"

DMG="$OUT_DIR/Wingman-${VERSION}.dmg"
rm -f "$DMG"
hdiutil create -volname "Wingman" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null

if [[ "$SIGN_ID" == "Developer ID Application:"* ]]; then
  echo "Signing DMG with $SIGN_ID..." >&2
  codesign --force --timestamp -s "$SIGN_ID" "$DMG"
  if [[ -n "$NOTARY_PROFILE" ]]; then
    echo "Submitting DMG for notarization (profile: $NOTARY_PROFILE)..." >&2
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
  fi
else
  echo "Note: built unsigned/ad-hoc DMG (set SIGN_ID='Developer ID Application: ...' for distribution)." >&2
fi

echo "DMG: $DMG"
shasum -a 256 "$DMG"
