#!/usr/bin/env bash
# Builds a universal (arm64 + x86_64) HeatMenu.app next to this script.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd -P)
APP="$HERE/HeatMenu.app"
BIN="$APP/Contents/MacOS/HeatMenu"
BUILD=$(mktemp -d "${TMPDIR:-/tmp}/heatmenu.XXXXXX")
trap 'rm -rf "$BUILD"' EXIT

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Heat</string>
  <key>CFBundleDisplayName</key><string>Heat</string>
  <key>CFBundleIdentifier</key><string>com.themuuln.heat.menu</string>
  <key>CFBundleExecutable</key><string>HeatMenu</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.1</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>com.themuuln.heat</string>
      <key>CFBundleURLSchemes</key><array><string>heat</string></array>
    </dict>
  </array>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# One slice per architecture, then lipo them into a single universal binary so
# the shipped app also runs on Intel Macs (Rosetta not required).
for arch in arm64 x86_64; do
  xcrun swiftc -O -parse-as-library -target "$arch-apple-macos26.0" \
    -o "$BUILD/HeatMenu-$arch" "$HERE/HeatMenu.swift" \
    -framework SwiftUI -framework AppKit -framework Charts
done
lipo -create "$BUILD/HeatMenu-arm64" "$BUILD/HeatMenu-x86_64" -output "$BIN"

codesign --force --sign - "$APP" >/dev/null
echo "built $APP ($(lipo -archs "$BIN"))"
