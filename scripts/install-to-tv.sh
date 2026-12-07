#!/bin/zsh
# Builds, signs and installs LibreTV on the first paired Apple TV. Re-run it when a free-team install expires (7 days).
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
DERIVED=build/DerivedData

DEVICE=$(xcrun devicectl list devices 2>/dev/null | awk '/AppleTV/ && /physical/ {for (i=1;i<=NF;i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) print $i}' | head -1)
[[ -n "$DEVICE" ]] || { echo "No paired Apple TV found. Pair it in Xcode (Shift-Cmd-2) first."; exit 1; }

xcodegen generate >/dev/null
xcodebuild -project LibreTV.xcodeproj -scheme LibreTV -destination "id=$DEVICE" \
  -derivedDataPath "$DERIVED" -allowProvisioningUpdates -quiet build
APP="$DERIVED/Build/Products/Debug-appletvos/LibreTV.app"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")
xcrun devicectl device install app --device "$DEVICE" "$APP" >/dev/null
xcrun devicectl device process launch --device "$DEVICE" "$BUNDLE_ID" >/dev/null
echo "Installed and launched $BUNDLE_ID on $DEVICE"
