#!/bin/zsh
# Builds "Battery Time.dmg": open it and drag the app to Applications.
set -e
cd "$(dirname "$0")"
./build.sh --no-install

STAGE=build/dmg
rm -rf "$STAGE" && mkdir -p "$STAGE"
cp -R "build/Battery Time.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

rm -f "build/Battery Time.dmg"
hdiutil create -volname "Battery Time" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "build/Battery Time.dmg" >/dev/null
echo "Created build/Battery Time.dmg"
