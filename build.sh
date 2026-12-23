#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="$ROOT/Sources"
APP="$ROOT/build/PowerTrack.app"
OUT="$ROOT/PowerTrack.dmg"
COMMON=("$SRC/Models.swift" "$SRC/Store.swift" "$SRC/Engine.swift" "$SRC/Collector.swift")

rm -rf "$ROOT/build" "$OUT"
mkdir -p "$APP/Contents/MacOS"

swiftc -swift-version 5 -O "${COMMON[@]}" "$SRC/App.swift" "$SRC/main.swift" -o "$APP/Contents/MacOS/PowerTrack"
swiftc -swift-version 5 -O "${COMMON[@]}" "$SRC/CLI.swift" "$SRC/cli/main.swift" -o "$APP/Contents/MacOS/powertrack-cli"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp "$ROOT/Resources/"* "$APP/Contents/Resources/"

chmod 755 "$APP/Contents/MacOS/PowerTrack" "$APP/Contents/MacOS/powertrack-cli"
chmod 644 "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP"

hdiutil create -volname "PowerTrack" -srcfolder "$APP" -ov -format UDZO "$OUT"
echo "DONE: $OUT"
