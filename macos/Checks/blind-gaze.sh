#!/bin/bash
# Export masked single-condition stimuli. Each reader gets a separate directory.
set -euo pipefail
if [[ $# != 3 ]]; then echo "Supply render directory and two new reader directories." >&2; exit 2; fi
input=$1
dirA=$2
dirB=$3
mkdir -p "$dirA" "$dirB"
trial() {
  local id=$1 name=$2 start=$3 group=$4 x y control corrected
  if [[ "$name" = johnny ]]; then x=432; y=12; else x=456; y=98; fi
  if [[ "$group" = A ]]; then corrected=$dirA; control=$dirB; else corrected=$dirB; control=$dirA; fi
  ffmpeg -nostdin -v error -n -ss "$(awk -v n="$start" 'BEGIN{print n/30}')" -i "$input/$name.mkv" \
    -filter_complex "[0:v]trim=end_frame=90,setpts=PTS-STARTPTS,select='eq(mod(n,10),5)',split[l][r]; \
    [l]crop=384:384:$x:$y,tile=3x3:padding=2[c];[r]crop=384:384:$((x+1280)):$y,tile=3x3:padding=2[t]" \
    -map '[c]' -map_metadata -1 -frames:v 1 -pix_fmt rgb24 -update 1 "$control/$id.png" \
    -map '[t]' -map_metadata -1 -frames:v 1 -pix_fmt rgb24 -update 1 "$corrected/$id.png"
}
trial 01 johnny 0 B
trial 02 akiyo 210 A
trial 03 johnny 210 A
trial 04 johnny 105 B
trial 05 akiyo 0 A
trial 06 akiyo 105 B
