#!/bin/bash
# Compile the two local test producers. Nothing captures or plays media here.
set -euo pipefail
cd "$(dirname "$0")/../.."
export MACOSX_DEPLOYMENT_TARGET=14.0
export CARGO_TARGET_DIR="$PWD/build/rust"
cargo build --locked --offline --release
mkdir -p build/device-install
for check in OutputCheck USBCall; do
  out="build/device-install/$check"
  xcrun swiftc -O -target "$(uname -m)-apple-macos14.0" -parse-as-library -swift-version 5 \
    -import-objc-header include/veilcast.h macos/{Session,Cameras,Picture,FaceEffects,Shoulders,Media,VirtualCamera}.swift \
    "macos/Checks/$check.swift" "$CARGO_TARGET_DIR/release/libveilcast.a" -o "$out"
  if [[ -n "${VEILCAST_SIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --sign "$VEILCAST_SIGN_IDENTITY" --timestamp=none "$out"
    codesign --verify --strict "$out"
  fi
done
