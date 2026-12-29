#!/bin/bash
# Builds for the iPhone simulator, boots it, launches the app, and saves build/simulator.png.
# Needs no Apple account and no secrets.
set -euo pipefail
# shellcheck source=ci/common.sh
. "$(dirname "$0")/common.sh"

detect_xcode_container

# Pick the first available numbered iPhone under the newest "-- iOS X.Y --" runtime, falling back to any iPhone.
devices="$(xcrun simctl list devices available)"
phone="$(printf '%s\n' "$devices" | awk '/^-- /{ios = /^-- iOS/} ios && /^ +iPhone [0-9]/{print; ios = 0}' | sed -n 's/.*(\([0-9A-F-]\{36\}\)).*/\1/p' | tail -1)"
if [ -z "$phone" ]; then
  phone="$(printf '%s\n' "$devices" | awk '/^-- /{ios = /^-- iOS/} ios && /^ +iPhone/{print; ios = 0}' | sed -n 's/.*(\([0-9A-F-]\{36\}\)).*/\1/p' | tail -1)"
fi
if [ -z "$phone" ]; then
  stop "This Mac has no iPhone simulator" "Install an iOS simulator runtime from Apple: \`xcodebuild -downloadPlatform iOS\`"
fi

work="$(mktemp -d "$TEMP/cap-sim-$RUN.XXXXXX")"
cleanup() {
  xcrun simctl shutdown "$phone" 2>/dev/null || true
  rm -rf "${work:?}"
}
trap cleanup EXIT

mkdir -p build
echo "Building $IOS_SCHEME for simulator $phone"
xcodebuild build "$XCODE_FLAG" "$XCODE_PATH" -scheme "$IOS_SCHEME" \
  -configuration Debug -sdk iphonesimulator \
  -destination "id=$phone" \
  -derivedDataPath "$work/derived" \
  CODE_SIGNING_ALLOWED=NO

app_path="$(find "$work/derived/Build/Products/Debug-iphonesimulator" -maxdepth 1 -name '*.app' | head -1)"
if [ -z "$app_path" ]; then
  stop "Simulator build produced no .app" "Expected an .app bundle under $work/derived/Build/Products/Debug-iphonesimulator."
fi

app_id="$(plutil -extract CFBundleIdentifier raw "$app_path/Info.plist")"
echo "Booting simulator $phone and launching $app_id"
xcrun simctl boot "$phone" 2>/dev/null || true
xcrun simctl bootstatus "$phone" -b
xcrun simctl install "$phone" "$app_path"
xcrun simctl launch "$phone" "$app_id"

# Give WKWebView time to finish rendering the first screen on a cold simulator.
sleep "${CI_SCREENSHOT_WAIT:-8}"
xcrun simctl io "$phone" screenshot --type=png build/simulator.png

if [ ! -s build/simulator.png ]; then
  stop "Simulator screenshot is empty" "xcrun simctl io screenshot did not write build/simulator.png."
fi
ls -lh build/simulator.png
sips -g pixelWidth -g pixelHeight build/simulator.png 2>/dev/null || true
