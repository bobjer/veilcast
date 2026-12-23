#!/bin/bash
# Explicit, time-limited test of the installed app. No physical-device fallback in Chrome.
set -euo pipefail
cd "$(dirname "$0")/../.."
app=/Applications/VeilCast.app
test -x "$app/Contents/MacOS/VeilCast"
node -e "require('playwright')"
if pgrep -x OBS >/dev/null; then
  echo "Quit the existing OBS session before starting this check." >&2
  exit 1
fi
log=$(mktemp -t veilcast-obs-call)
echo "Diagnostic log $log"
open -n -g --stderr "$log" "$app" --args --check-obs-usb
ready=false
for attempt in {1..10}; do
  sleep 3
  if grep -Fq 'VeilCast check ready=true live=true' "$log"; then
    ready=true
    break
  fi
  if grep -Fq 'VeilCast check ready=false' "$log"; then break; fi
done
if [[ "$ready" != true ]]; then
  grep '^VeilCast check' "$log" >&2 || echo 'Check camera and microphone permissions for VeilCast.' >&2
  exit 1
fi
result=0
node macos/Checks/call.cjs --obs || result=$?
for attempt in {1..10}; do
  if grep -Fq 'VeilCast check frames=' "$log" && ! pgrep -x OBS >/dev/null; then break; fi
  sleep 3
done
grep '^VeilCast check' "$log"
if grep -Fq 'VeilCast check ready=false' "$log" || ! grep -Eq 'VeilCast check frames=[1-9]' "$log" || pgrep -x OBS >/dev/null; then
  echo "VeilCast did not complete the timed session cleanly." >&2
  exit 1
fi
exit "$result"
