#!/bin/bash
set -euo pipefail
portrait="${1:?Supply an absolute path to a portrait with visible eyes and shoulders}"
cd "$(dirname "$0")/.."
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" -parse-as-library \
  -import-objc-header include/veilcast.h macos/Picture.swift macos/FaceEffects.swift macos/Shoulders.swift macos/Media.swift \
  macos/Checks/VisionCheck.swift build/rust/release/libveilcast.a -o build/vision-check
build/vision-check "$portrait"
