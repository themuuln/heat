#!/usr/bin/env bash
# Builds HeatMenu.app (SwiftUI menu bar + Dock menu) next to this script.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd -P)
APP="$HERE/HeatMenu.app"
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
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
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

xcrun swiftc -O -parse-as-library -target arm64-apple-macos26.0 \
  -o "$APP/Contents/MacOS/HeatMenu" "$HERE/HeatMenu.swift" \
  -framework SwiftUI -framework AppKit -framework Charts
codesign --force --sign - "$APP" >/dev/null
echo "built $APP"
