#!/bin/bash
# Input files are paired FFV1 renders named johnny.mkv and akiyo.mkv.
# Reproduce the exact order used for the pilot. Keep this key from the reader.
set -euo pipefail
if [[ $# != 3 || ( "$3" != "A" && "$3" != "B" ) ]]; then echo "Supply render directory, presentation directory, and A or B." >&2; exit 2; fi
input=$1
output=$2
series=$3
mkdir -p "$output"
pair() {
  local id=$1 name=$2 start=$3 side=$4 x y a b
  if [[ "$name" = johnny ]]; then x=432; y=12; else x=456; y=98; fi
  a=$x
  b=$((x+1280))
  if [[ "$series" = B ]]; then
    if [[ "$side" = L ]]; then side=R; else side=L; fi
  fi
  if [[ "$side" = L ]]; then a=$((x+1280)); b=$x; fi
  ffmpeg -nostdin -v error -n -ss "$(awk -v n="$start" 'BEGIN{print n/30}')" -i "$input/$name.mkv" \
    -filter_complex "[0:v]trim=end_frame=90,setpts=PTS-STARTPTS,split[p][q]; \
      [p]crop=384:384:$a:$y[left];[q]crop=384:384:$b:$y[right]; \
      [left][right]hstack=2,setsar=1,split=2[movie][grid]; \
      [grid]select='eq(mod(n,15),7)',split=2[g1][g2]; \
      [g1]crop=384:384:0:0,tile=2x3:padding=2[t1]; \
      [g2]crop=384:384:384:0,tile=2x3:padding=2[t2]; \
      [t1][t2]xstack=inputs=2:layout=0_0|790_0:fill=0x23262c[sheet]" \
    -map '[movie]' -map_metadata -1 -an -c:v libx264 -crf 10 -pix_fmt yuv420p -movflags +faststart "$output/$id.mp4" \
    -map '[sheet]' -map_metadata -1 -frames:v 1 -pix_fmt rgb24 -update 1 "$output/$id.png"
}

pair 01 johnny 0 L
pair 02 akiyo 210 L
pair 03 johnny 210 R
pair 04 johnny 105 R
pair 05 akiyo 0 L
pair 06 akiyo 105 R
