#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CARGO_TARGET_DIR="$PWD/build/rust"
export MACOSX_DEPLOYMENT_TARGET=14.0
cargo build --release --locked --offline
APP="${VEILCAST_APP:-build/VeilCast.app}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
OBS="${VEILCAST_OBS_APP:-/Applications/OBS.app}"
mkdir -p "$APP/Contents/Frameworks"
ditto "$OBS/Contents/Frameworks/Syphon.framework" "$APP/Contents/Frameworks/Syphon.framework"
cp "$OBS/Contents/PlugIns/mac-syphon.plugin/Contents/Resources/syphon_license.txt" "$APP/Contents/Resources/syphon_license.txt"
codesign --force --sign "${VEILCAST_SIGN_IDENTITY:--}" "$APP/Contents/Frameworks/Syphon.framework"
cp macos/VeilCast.lua "$APP/Contents/Resources/VeilCast.lua"
cp macos/Info.plist "$APP/Contents/Info.plist"
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" -parse-as-library \
  -import-objc-header macos/Syphon.h -F "$APP/Contents/Frameworks" -framework Syphon -Xlinker -rpath -Xlinker @executable_path/../Frameworks macos/*.swift "$CARGO_TARGET_DIR/release/libveilcast.a" \
  -o "$APP/Contents/MacOS/VeilCast"
plutil -lint "$APP/Contents/Info.plist"
if [[ -n "${VEILCAST_SIGN_IDENTITY:-}" ]]; then
  codesign --force --options runtime --timestamp=none --sign "$VEILCAST_SIGN_IDENTITY" --entitlements macos/Capture.entitlements "$APP"
else
  codesign --force --sign - "$APP"
fi
codesign --verify --deep --strict "$APP"
