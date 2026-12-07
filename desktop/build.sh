#!/bin/bash
# Builds the desktop packages: dist/LibreTV-Windows.zip and dist/LibreTV-Mac.dmg.
# Each bundles the LibreTV server, Node.js and the TV-style UI in web/.
#
# Optional, never committed (desktop/private/):
#   sources.json  — the built-in source list (LibreTV format: [{name, url, isAdult?}]); without it, no sources
#   password.txt  — the local server's password; generated on first build
#   sync-url.txt  — the account sync server (https://… of the deployed sync/ worker); without it, no 账号同步
# Needs: gh (to download LibreTV), curl, Xcode command line tools (for the Mac app).
set -euo pipefail

LIBRETV_VERSION=2.24.3
NODE_VERSION=v26.14.0
HERE="$(cd "$(dirname "$0")" && pwd)"
CACHE="$HERE/.cache"
PRIVATE="$HERE/private"
DIST="$HERE/dist"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$CACHE" "$PRIVATE" "$DIST"

# —— downloads, verified against the publishers' checksums ——
cd "$CACHE"
LIBRETV_TAR="libretv-$LIBRETV_VERSION-standalone.tar.gz"
if [ ! -f "$LIBRETV_TAR" ] || ! shasum -a 256 -c SHA256SUMS >/dev/null 2>&1; then
  gh release download "v$LIBRETV_VERSION" -R LibreSpark/LibreTV -p "$LIBRETV_TAR" -p SHA256SUMS --clobber
fi
shasum -a 256 -c SHA256SUMS
[ -f SHASUMS256.txt ] || curl -fsSLO "https://nodejs.org/dist/$NODE_VERSION/SHASUMS256.txt"
for f in "node-$NODE_VERSION-win-x64.zip" "node-$NODE_VERSION-darwin-arm64.tar.gz" "node-$NODE_VERSION-darwin-x64.tar.gz"; do
  [ -f "$f" ] || curl -fsSLO "https://nodejs.org/dist/$NODE_VERSION/$f"
  grep " $f\$" SHASUMS256.txt | shasum -a 256 -c -
done

# —— private inputs ——
[ -f "$PRIVATE/password.txt" ] || openssl rand -hex 16 > "$PRIVATE/password.txt"
PASSWORD="$(tr -d '[:space:]' < "$PRIVATE/password.txt")"
SOURCES="$PRIVATE/sources.json"
if [ ! -f "$SOURCES" ]; then
  echo "注意：没有 private/sources.json，打包出来的版本不带片源" >&2
  SOURCES="$WORK/empty-sources.json"
  echo "[]" > "$SOURCES"
fi
SYNC_URL="$( [ -f "$PRIVATE/sync-url.txt" ] && tr -d '[:space:]' < "$PRIVATE/sync-url.txt" || true)"
SOURCE_COUNT="$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$SOURCES")"

inject() { # file: replaces build placeholders in place
  python3 -I - "$1" "$PASSWORD" "$LIBRETV_VERSION" "$SOURCE_COUNT" "$SYNC_URL" <<'PY'
import sys
path, password, version, count, sync_url = sys.argv[1:]
raw = open(path, 'rb').read()
bom = raw.startswith(b'\xef\xbb\xbf')
text = raw.decode('utf-8-sig')
for k, v in {'__LTV_PASSWORD__': password, '__VERSION__': version, '__SOURCE_COUNT__': count, '__BUILD__': '1', '__LTV_SYNC_URL__': sync_url}.items():
    text = text.replace(k, v)
open(path, 'wb').write((b'\xef\xbb\xbf' if bom else b'') + text.encode('utf-8'))
PY
}

# —— common payload: server + UI + launcher + sources ——
COMMON="$WORK/common"
mkdir -p "$COMMON/app"
tar -xzf "$CACHE/$LIBRETV_TAR" -C "$COMMON/app"
cp -R "$HERE/web" "$COMMON/app/public/tv"
cp "$HERE/autologin.html" "$COMMON/app/public/autologin.html"
cp "$HERE/launcher.js" "$COMMON/launcher.js"
cp "$SOURCES" "$COMMON/sources.json"
inject "$COMMON/app/public/autologin.html"
inject "$COMMON/launcher.js"
inject "$COMMON/app/public/tv/js/sync.js"

# —— Windows: folder zip with START.bat / INSTALL.bat ——
WIN="$WORK/win/LibreTV"
mkdir -p "$WIN/node" "$WIN/tools"
cp -R "$COMMON/." "$WIN/"
unzip -q "$CACHE/node-$NODE_VERSION-win-x64.zip" -d "$WORK/nodewin"
cp "$WORK/nodewin/node-$NODE_VERSION-win-x64/node.exe" "$WORK/nodewin/node-$NODE_VERSION-win-x64/LICENSE" "$WIN/node/"
cp "$HERE/windows/START.bat" "$HERE/windows/INSTALL.bat" "$HERE/windows/LibreTV.ico" "$WIN/"
cp "$HERE/windows/install.ps1" "$HERE/windows/uninstall.ps1" "$WIN/tools/"
inject "$WIN/tools/install.ps1"
# Notepad-friendly: UTF-8 with BOM, CRLF.
python3 -I -c 'import sys; t=open(sys.argv[1],encoding="utf-8").read().replace("\r\n","\n").replace("\n","\r\n"); open(sys.argv[2],"w",encoding="utf-8-sig",newline="").write(t)' "$HERE/windows/README.txt" "$WIN/README.txt"
inject "$WIN/README.txt"
rm -f "$DIST/LibreTV-Windows.zip"
(cd "$WORK/win" && zip -qr -X "$DIST/LibreTV-Windows.zip" LibreTV)

# —— macOS: universal LibreTV.app in a drag-to-install DMG ——
APP="$WORK/mac/LibreTV.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/node"
cp -R "$COMMON/." "$APP/Contents/Resources/"
for arch in arm64 x86_64; do
  xcrun swiftc -O -target "$arch-apple-macos14" "$HERE/mac/main.swift" -o "$WORK/LibreTV-$arch"
done
lipo -create "$WORK/LibreTV-arm64" "$WORK/LibreTV-x86_64" -output "$APP/Contents/MacOS/LibreTV"
for arch in arm64 x64; do
  mkdir -p "$WORK/node-$arch"
  tar -xzf "$CACHE/node-$NODE_VERSION-darwin-$arch.tar.gz" -C "$WORK/node-$arch" --strip-components 2 "node-$NODE_VERSION-darwin-$arch/bin/node"
done
lipo -create "$WORK/node-arm64/node" "$WORK/node-x64/node" -output "$APP/Contents/Resources/node/node"
tar -xzf "$CACHE/node-$NODE_VERSION-darwin-arm64.tar.gz" -C "$WORK" "node-$NODE_VERSION-darwin-arm64/LICENSE"
cp "$WORK/node-$NODE_VERSION-darwin-arm64/LICENSE" "$APP/Contents/Resources/node/LICENSE"
cp "$HERE/mac/Info.plist" "$APP/Contents/Info.plist"
cp "$HERE/mac/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
inject "$APP/Contents/Info.plist"
# Ad-hoc signature: lipo drops Node's own, and Apple silicon only runs signed code.
codesign --force -s - "$APP/Contents/Resources/node/node"
codesign --force -s - "$APP"

DMG_SRC="$WORK/dmg"
mkdir -p "$DMG_SRC"
cp -R "$APP" "$DMG_SRC/"
ln -s /Applications "$DMG_SRC/Applications"
cp "$HERE/mac/安装说明.txt" "$DMG_SRC/"
inject "$DMG_SRC/安装说明.txt"
rm -f "$DIST/LibreTV-Mac.dmg"
hdiutil create -quiet -volname "LibreTV" -srcfolder "$DMG_SRC" -fs HFS+ -format UDZO -imagekey zlib-level=9 "$DIST/LibreTV-Mac.dmg"

ls -lh "$DIST"
