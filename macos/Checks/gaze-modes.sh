#!/bin/bash
# Pass the local Xiph clip directory, a fresh output folder and a separate reader folder.
set -euo pipefail
if [[ $# != 3 ]]; then echo "Supply clips, renders and reader directories." >&2; exit 2; fi
root=$(cd "$(dirname "$0")/../.." && pwd)
mkdir -p "$2" "$3"
(
  cd "$root"
  export CARGO_TARGET_DIR="$root/build/rust" MACOSX_DEPLOYMENT_TARGET=14.0
  cargo build --locked --offline --release
  xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" -parse-as-library \
    -import-objc-header include/veilcast.h macos/{Picture,FaceEffects,Shoulders}.swift \
    macos/Checks/GazeModes.swift build/rust/release/libveilcast.a -o build/gaze-modes
)
for clip in johnny akiyo; do
  if [[ "$clip" = johnny ]]; then filename=Johnny_1280x720_60.webm; else filename=akiyo_cif.y4m; fi
  ffmpeg -nostdin -v error -i "$1/$filename" -an -frames:v 90 \
    -vf 'fps=30,scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2' \
    -pix_fmt bgra -f rawvideo pipe:1 |
    "$root/build/gaze-modes" "$clip" |
    ffmpeg -nostdin -v error -n -f rawvideo -pix_fmt bgra -s 1536x384 -r 30 -i pipe:0 -c:v ffv1 "$2/$clip.mkv"
done

# Each condition appears only once per scene, with no visible labels.
renders=$2
reader=$3
sample() {
  ffmpeg -nostdin -v error -n -i "$renders/$2.mkv" -vf "crop=384:384:$((384*$3)):0,select='eq(mod(n,6),3)',tile=3x5:padding=2" \
    -map_metadata -1 -frames:v 1 -pix_fmt rgb24 -update 1 "$reader/$1.png"
}
sample 01 akiyo 2
sample 02 akiyo 1
sample 03 johnny 0
sample 04 johnny 1
sample 05 johnny 2
sample 06 johnny 3
sample 07 akiyo 3
sample 08 akiyo 0
