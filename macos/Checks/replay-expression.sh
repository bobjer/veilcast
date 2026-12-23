#!/bin/bash
# ./macos/Checks/replay-expression.sh local-video output-prefix [--gaze]
set -euo pipefail
if [[ $# != 2 && ( $# != 3 || "$3" != --gaze ) ]]; then echo "Supply an input video, output prefix and optionally --gaze." >&2; exit 2; fi
root=$(cd "$(dirname "$0")/../.." && pwd)
if [[ -e "$2.csv" || -e "$2.mkv" ]]; then echo "Use a new output prefix." >&2; exit 2; fi
(
  cd "$root"
  export CARGO_TARGET_DIR="$root/build/rust"
  export MACOSX_DEPLOYMENT_TARGET=14.0
  cargo build --locked --offline --release
  xcrun swiftc -O -target "$(uname -m)-apple-macos14.0" -swift-version 5 -parse-as-library \
    -import-objc-header include/veilcast.h macos/{Picture,FaceEffects,Shoulders}.swift \
    macos/Checks/ExpressionReplay.swift build/rust/release/libveilcast.a -o build/replay-expression
)
ffmpeg -nostdin -v error -i "$1" -an \
  -vf 'fps=30,scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2' \
  -pix_fmt bgra -f rawvideo pipe:1 |
  "$root/build/replay-expression" "$2.csv" "${@:3}" |
  ffmpeg -nostdin -v error -n -f rawvideo -pix_fmt bgra -s 2560x720 -r 30 -i pipe:0 -c:v ffv1 "$2.mkv"
