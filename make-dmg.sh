#!/bin/zsh
# Builds dist/Battery-Time.dmg: open it and drag the app to Applications.
set -e
cd "$(dirname "$0")"
./build.sh --no-install

STAGE=build/dmg
rm -rf "$STAGE" && mkdir -p "$STAGE" dist
cp -R "build/Battery Time.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/If it won't open.txt" <<'EOF'
Battery Time isn't from the App Store, so the first time you open it
macOS may say it can't verify the app.

To open it anyway:
1. Open System Settings → Privacy & Security
2. Scroll down and click "Open Anyway" next to Battery Time
3. Confirm with your password or Touch ID

You only need to do this once.
EOF

rm -f dist/Battery-Time.dmg
hdiutil create -volname "Battery Time" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov dist/Battery-Time.dmg >/dev/null 2>&1
echo "Created dist/Battery-Time.dmg"
