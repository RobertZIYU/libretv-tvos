#!/bin/zsh
# Builds, signs and installs LibreTV on the first paired Apple TV (tv), iPhone (iphone) or iPad (ipad).
# Re-run it when a free-team install expires (7 days).
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
DERIVED=build/DerivedData

case "${1:-}" in
  tv) MATCH='AppleTV'; SCHEME=LibreTV; PRODUCTS=Debug-appletvos; NAME="Apple TV" ;;
  iphone) MATCH='iPhone'; SCHEME=LibreTV-iOS; PRODUCTS=Debug-iphoneos; NAME="iPhone" ;;
  ipad) MATCH='iPad'; SCHEME=LibreTV-iOS; PRODUCTS=Debug-iphoneos; NAME="iPad" ;;
  *) echo "Usage: $0 tv|iphone|ipad"; exit 2 ;;
esac

DEVICE=$(xcrun devicectl list devices 2>/dev/null | awk -v m="$MATCH" '$0 ~ m && /physical/ {for (i=1;i<=NF;i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) print $i}' | head -1)
[[ -n "$DEVICE" ]] || { echo "No paired $NAME found. Pair it in Xcode (Shift-Cmd-2) first."; exit 1; }

xcodegen generate >/dev/null
xcodebuild -project LibreTV.xcodeproj -scheme "$SCHEME" -destination "id=$DEVICE" \
  -derivedDataPath "$DERIVED" -allowProvisioningUpdates -quiet build
APP="$DERIVED/Build/Products/$PRODUCTS/LibreTV.app"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")
xcrun devicectl device install app --device "$DEVICE" "$APP" >/dev/null
xcrun devicectl device process launch --device "$DEVICE" "$BUNDLE_ID" >/dev/null
echo "Installed and launched $BUNDLE_ID on $DEVICE"
