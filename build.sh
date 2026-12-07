#!/bin/zsh
# Builds "Battery Time.app" and installs it to ~/Applications
set -e
cd "$(dirname "$0")"
APP="build/Battery Time.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp icon/AppIcon.icns "$APP/Contents/Resources/"

swiftc -O BatteryTime.swift -o "$APP/Contents/MacOS/BatteryTime" \
  -framework Cocoa -framework IOKit -framework ServiceManagement

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Battery Time</string>
  <key>CFBundleIdentifier</key><string>local.batterytime</string>
  <key>CFBundleExecutable</key><string>BatteryTime</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.1.1</string>
  <key>CFBundleVersion</key><string>4</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF

codesign --force --sign - "$APP"

[[ "$1" == "--no-install" ]] && exit 0

mkdir -p ~/Applications
pkill -x BatteryTime 2>/dev/null || true
rm -rf ~/Applications/"Battery Time.app"
cp -R "$APP" ~/Applications/
open ~/Applications/"Battery Time.app"
echo "Installed and launched ~/Applications/Battery Time.app"
