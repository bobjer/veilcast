#!/bin/bash
# Build and sign into a fresh staging directory. Never install or activate here.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${VEILCAST_TEAM_ID:?Apple Team ID required}"
: "${VEILCAST_SIGN_IDENTITY:?Apple signing identity required}"
: "${VEILCAST_APP_PROFILE:?Provisioning profile for org.veilcast.VeilCast required}"
: "${VEILCAST_CAMERA_PROFILE:?Provisioning profile for org.veilcast.VeilCast.Camera required}"
[[ "$VEILCAST_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] && [[ "$VEILCAST_SIGN_IDENTITY" != "-" ]] || exit 2
test -f "$VEILCAST_APP_PROFILE"
test -f "$VEILCAST_CAMERA_PROFILE"
mkdir -p build
stage=$(mktemp -d "$PWD/build/signed.XXXXXX")
app="$stage/VeilCast.app"
bundle="org.veilcast.VeilCast.Camera.systemextension"
ext="$app/Contents/Library/SystemExtensions/$bundle"
VEILCAST_APP="$app" ./macos/build.sh
./macos/Camera/build.sh
./macos/Audio/build.sh
mkdir -p "$app/Contents/Library/SystemExtensions"
ditto "build/$bundle" "$ext"
ditto build/VeilCastAudio.driver "$stage/VeilCastAudio.driver"
cp "$VEILCAST_APP_PROFILE" "$app/Contents/embedded.provisionprofile"
cp "$VEILCAST_CAMERA_PROFILE" "$ext/Contents/embedded.provisionprofile"
for kind in Host Camera; do
  sed "s/TEAM_PREFIX/$VEILCAST_TEAM_ID/g" "macos/Camera/$kind.entitlements" > "$stage/$kind.entitlements"
  plutil -lint "$stage/$kind.entitlements"
done
codesign --force --options runtime --sign "$VEILCAST_SIGN_IDENTITY" --entitlements "$stage/Camera.entitlements" "$ext"
codesign --force --options runtime --sign "$VEILCAST_SIGN_IDENTITY" --entitlements "$stage/Host.entitlements" "$app"
codesign --force --options runtime --sign "$VEILCAST_SIGN_IDENTITY" "$stage/VeilCastAudio.driver"
codesign --verify --deep --strict "$app"
codesign --verify --strict "$stage/VeilCastAudio.driver"
printf 'Signed local build in %s\n' "$stage"
