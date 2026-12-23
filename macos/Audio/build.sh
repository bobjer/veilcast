#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_TARGET_DIR="$PWD/build/rust"
cargo build --locked --offline --release
bundle=build/VeilCastAudio.driver
mkdir -p "$bundle/Contents/MacOS"
cp macos/Audio/Info.plist "$bundle/Contents/"
exe="$bundle/Contents/MacOS/VeilCastAudio"
xcrun clang -O2 -std=c11 -Werror -Iinclude -framework CoreAudio -framework CoreFoundation -bundle \
   macos/Audio/Adapter.c "$CARGO_TARGET_DIR/release/libveilcast.a" -Wl,-dead_strip -o "$exe"
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
xcrun clang -std=c11 -Werror -framework CoreAudio -framework CoreFoundation macos/Audio/Check.c -o build/check-audio
build/check-audio "$exe"
