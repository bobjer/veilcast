#!/bin/bash
# Usage: ./macos/Checks/replay-shoulders.sh /path/to/clip [...]
set -euo pipefail
if (( $# == 0 )); then echo "Supply at least one test video." >&2; exit 2; fi
root=$(cd "$(dirname "$0")/../.." && pwd)
(
  cd "$root"
  export CARGO_TARGET_DIR="$root/build/rust"
  export MACOSX_DEPLOYMENT_TARGET=14.0
  cargo build --locked --offline --release
  xcrun swiftc -O -target "$(uname -m)-apple-macos14.0" -swift-version 5 -parse-as-library \
    -import-objc-header include/veilcast.h macos/{Picture,FaceEffects,Shoulders}.swift \
    macos/Checks/ShoulderReplay.swift build/rust/release/libveilcast.a -o build/replay-shoulders
)
for clip in "$@"; do
  printf '%s  ' "$(basename "$clip")"
  ffmpeg -nostdin -v error -i "$clip" -an -vf 'fps=30,scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2' \
    -pix_fmt bgra -f rawvideo pipe:1 | "$root/build/replay-shoulders"
done
