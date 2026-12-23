#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=${VEILCAST_APP:-build/VeilCast.app}
if [[ -z "${VEILCAST_APP:-}" && ! -d "$app" ]]; then app=/Applications/VeilCast.app; fi
exe="$app/Contents/MacOS/VeilCast"
if [[ ! -x "$exe" ]]; then echo 'Build VeilCast first with ./macos/build.sh' >&2; exit 1; fi
case "${1:-}" in
  --check)
    output=$("$exe" --check-cameras)
    printf '%s\n' "$output"
    grep -Fqx "OBS Virtual Camera registered: true" <<<"$output"
    ;;
  "") exec "$exe" --setup-virtual-camera ;;
  *) echo "Usage: $0 [--check]" >&2; exit 2 ;;
esac
