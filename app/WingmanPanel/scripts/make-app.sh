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
# bundle the local Python service + bootstrap script (BUNDLE_SERVICE=0 to skip)
if [ "${BUNDLE_SERVICE:-1}" != 0 ]; then
  SVC="$APP/Contents/Resources/service"
  mkdir -p "$SVC/wingmand"
  cp -R ../../wingmand/. "$SVC/wingmand/"
  find "$SVC/wingmand" -name "__pycache__" -type d -exec rm -rf {} + 2>/dev/null || true
  find "$SVC/wingmand" -name "*.pyc" -delete 2>/dev/null || true
  cp ../../pyproject.toml ../../uv.lock ../../examples/profile.example.json "$SVC/"
  cp scripts/bootstrap-service.sh "$SVC/bootstrap-service.sh"
  chmod +x "$SVC/bootstrap-service.sh"
fi
# desktop widget (WidgetKit extension, ../WingmanWidget); SKIP_WIDGET=1 to leave it out
WIDGET=""
if [ "${SKIP_WIDGET:-0}" != 1 ] && command -v xcodebuild >/dev/null; then
  W="$(cd ../WingmanWidget && pwd)"
  if xcodebuild -quiet -project "$W/WingmanWidget.xcodeproj" -target WingmanWidget -configuration Release CODE_SIGNING_ALLOWED=NO SYMROOT="$W/build" build; then
    mkdir -p "$APP/Contents/PlugIns"; cp -R "$W/build/Release/WingmanWidget.appex" "$APP/Contents/PlugIns/"; WIDGET="$APP/Contents/PlugIns/WingmanWidget.appex"
  else echo "warning: widget build failed; Wingman.app built without the widget" >&2; fi
fi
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
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>Wingman links</string><key>CFBundleURLSchemes</key><array><string>wingman</string></array></dict></array>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Wingman transcribes your side of meetings on this Mac. No audio is stored.</string>
  <key>NSAudioCaptureUsageDescription</key><string>Wingman transcribes the meeting audio on this Mac. No audio is stored.</string>
</dict></plist>
PLIST
# stable identity keeps macOS permissions (mic, system audio) across rebuilds; falls back to ad-hoc
SIGN_ID="${SIGN_ID:-Wingman Local}"
security find-identity -p codesigning 2>/dev/null | grep -q "\"$SIGN_ID\"" || SIGN_ID="-"
SIGN_ARGS=(--force -s "$SIGN_ID")
if [[ "$SIGN_ID" == "Developer ID Application:"* ]]; then
  SIGN_ARGS+=(--options runtime --timestamp)
fi
# sign inside-out: the widget needs its own sandbox entitlements (--deep would drop them)
[ -n "$WIDGET" ] && codesign "${SIGN_ARGS[@]}" --entitlements ../WingmanWidget/WingmanWidget.entitlements "$WIDGET" >/dev/null 2>&1
codesign "${SIGN_ARGS[@]}" "$APP" >/dev/null 2>&1
if [ -n "$WIDGET" ]; then   # register so the widget shows in the gallery without a first launch
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" >/dev/null 2>&1 || true
  pluginkit -a "$WIDGET" >/dev/null 2>&1 || true
fi
echo "$APP"
