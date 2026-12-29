#!/bin/bash
# Builds an unsigned Release device binary and packages build/App-unsigned.ipa.
# Needs no Apple account and no secrets.
set -euo pipefail
# shellcheck source=ci/common.sh
. "$(dirname "$0")/common.sh"

detect_xcode_container

work="$(mktemp -d "$TEMP/cap-unsigned-$RUN.XXXXXX")"
trap 'rm -rf "${work:?}"' EXIT

mkdir -p build "$work/ipa/Payload"
root_dir="$PWD"

echo "Building unsigned Release iOS device app"
xcodebuild build "$XCODE_FLAG" "$XCODE_PATH" -scheme "$IOS_SCHEME" \
  -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$work/derived" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""

app_path="$(find "$work/derived/Build/Products/Release-iphoneos" -maxdepth 1 -name '*.app' | head -1)"
if [ -z "$app_path" ]; then
  stop "Unsigned device build produced no .app" "Expected an .app bundle under $work/derived/Build/Products/Release-iphoneos."
fi

cp -R "$app_path" "$work/ipa/Payload/"
rm -f "$root_dir/build/App-unsigned.ipa"
(cd "$work/ipa" && zip -qry "$root_dir/build/App-unsigned.ipa" Payload)

if [ ! -s "$root_dir/build/App-unsigned.ipa" ]; then
  stop "Failed to package unsigned .ipa" "build/App-unsigned.ipa was not created."
fi
ls -lh build/App-unsigned.ipa
