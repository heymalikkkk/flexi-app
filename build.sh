#!/bin/bash
# Builds build/Flexi.app (Apple silicon + Intel) and the installer, build/Flexi.dmg.
set -euo pipefail
cd "$(dirname "$0")"
rm -rf build
APP=build/dmg/Flexi.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
pids=()
for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macos14.0" -module-name Flexi Sources/*.swift -o "build/Flexi-$arch" &
  pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid"; done
lipo -create build/Flexi-arm64 build/Flexi-x86_64 -output "$APP/Contents/MacOS/Flexi"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/Flexi.icns "$APP/Contents/Resources/"
codesign --force --sign - "$APP"
ln -s /Applications build/dmg/Applications
hdiutil create -quiet -volname Flexi -srcfolder build/dmg -format UDZO build/Flexi.dmg
cp -R "$APP" build/Flexi.app
echo "Built build/Flexi.app and build/Flexi.dmg"
