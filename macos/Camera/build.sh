#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
bundle=build/org.veilcast.VeilCast.Camera.systemextension
mkdir -p "$bundle/Contents/MacOS"
sed "s/TEAM_PREFIX/${VEILCAST_TEAM_ID:-LOCALTEST}/g" macos/Camera/Info.plist > "$bundle/Contents/Info.plist"
exe="$bundle/Contents/MacOS/VeilCastCamera"
xcrun swiftc -target "$(uname -m)-apple-macos14.0" -O -parse-as-library -swift-version 5 macos/Camera/Extension.swift -o "$exe"
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
"$exe" --check
