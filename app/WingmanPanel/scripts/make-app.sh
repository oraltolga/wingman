#!/usr/bin/env bash
# Build Wingman.app (menu-bar app, no Dock icon) into ${DEST:-~/Applications}.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
DEST="${DEST:-$HOME/Applications}"; APP="$DEST/Wingman.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/WingmanPanel "$APP/Contents/MacOS/Wingman"
[ -f assets/Wingman.icns ] && cp assets/Wingman.icns "$APP/Contents/Resources/Wingman.icns"
[ -f assets/MenuBarIcon.png ] && cp assets/MenuBarIcon*.png "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Wingman</string>
  <key>CFBundleDisplayName</key><string>Wingman</string>
  <key>CFBundleIdentifier</key><string>com.verluna.wingman</string>
  <key>CFBundleExecutable</key><string>Wingman</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleIconFile</key><string>Wingman</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Wingman transcribes your side of meetings on this Mac. No audio is stored.</string>
  <key>NSAudioCaptureUsageDescription</key><string>Wingman transcribes the meeting audio on this Mac. No audio is stored.</string>
</dict></plist>
PLIST
# stable identity keeps macOS permissions (mic, system audio) across rebuilds; falls back to ad-hoc
SIGN_ID="${SIGN_ID:-Wingman Local}"
if security find-identity -p codesigning 2>/dev/null | grep -q "\"$SIGN_ID\""; then codesign --force --deep -s "$SIGN_ID" "$APP" >/dev/null 2>&1
else codesign --force --deep -s - "$APP" >/dev/null; fi
echo "$APP"
