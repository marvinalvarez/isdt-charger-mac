#!/bin/bash
# Test, build and sign the app into build/. "./build.sh install" also copies it to /Applications.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="$ROOT/build"
APP="$OUT/ISDT Charger.app"
mkdir -p "$OUT/tmp" "$OUT/module-cache"
export TMPDIR="$OUT/tmp"
FLAGS=(-swift-version 5 -module-cache-path "$OUT/module-cache" -target "$(uname -m)-apple-macosx15.0")

swiftc "${FLAGS[@]}" "$ROOT/Sources/Protocol.swift" "$ROOT/Sources/Records.swift" "$ROOT/Tests/main.swift" -o "$OUT/tests"
"$OUT/tests"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc "${FLAGS[@]}" -O -parse-as-library "$ROOT"/Sources/*.swift -o "$APP/Contents/MacOS/ISDTCharger"
swiftc "${FLAGS[@]}" "$ROOT/make_icon.swift" -o "$OUT/make_icon"
"$OUT/make_icon" "$OUT/AppIcon.iconset"
iconutil -c icns "$OUT/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "${1:-}" = "install" ]; then
    rm -rf "/Applications/ISDT Charger.app"
    ditto "$APP" "/Applications/ISDT Charger.app"
    echo "Installed /Applications/ISDT Charger.app"
fi
