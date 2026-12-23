#!/bin/bash
# Explicit test using physical speakers and microphone. Run from repo root.
set -euo pipefail
: "${1:?Supply receiver SSH destination}"
: "${2:?Supply WebM file}"
: "${VEILCAST_TEST_SPEAKER:?Supply the exact physical speaker name}"
: "${VEILCAST_TEST_MICROPHONE:?Supply the exact physical microphone name}"
system_profiler SPAudioDataType | grep -F -A 6 -- "${VEILCAST_TEST_SPEAKER}:" | grep -q 'Default Output Device: Yes'
volume=$(osascript -e 'output volume of (get volume settings)')
test "$(osascript -e 'output muted of (get volume settings)')" = false
restore_volume() {
  if [[ "$(osascript -e 'output volume of (get volume settings)')" == 30 ]]; then
    osascript -e "set volume output volume $volume"
  fi
  osascript -e 'get volume settings'
}
trap restore_volume EXIT
trap 'exit 130' INT TERM
osascript -e 'set volume output volume 30'
node checks/pair.cjs "$1" "$2" --physical
