#!/bin/bash
# Builds LiveTake.app and LiveTake.dmg from this repository (macOS only).
#   Packaging/build_app.sh <output folder>
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-$REPO/dist}"
cd "$REPO"
VERSION=$(sed -nE 's/.*string = "([^"]+)".*/\1/p' Sources/LiveTakeUI/Version.swift)

swift build -c release --product LiveTake
BIN="$(swift build -c release --show-bin-path)/LiveTake"

WORK="$(mktemp -d)"
APP="$WORK/LiveTake.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LiveTake"

# Icon
ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Packaging/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Packaging/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>LiveTake</string>
  <key>CFBundleDisplayName</key><string>LiveTake ECS</string>
  <key>CFBundleIdentifier</key><string>com.elevencreativestudio.livetake</string>
  <key>CFBundleExecutable</key><string>LiveTake</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Eleven Creative Studio</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"

mkdir -p "$OUT"
rm -rf "$OUT/LiveTake.app" "$OUT/LiveTake.dmg"
cp -R "$APP" "$OUT/LiveTake.app"
STAGE="$WORK/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "LiveTake" -srcfolder "$STAGE" -ov -format UDZO "$OUT/LiveTake.dmg" >/dev/null
rm -rf "$WORK"
echo "LiveTake $VERSION → $OUT/LiveTake.dmg"
