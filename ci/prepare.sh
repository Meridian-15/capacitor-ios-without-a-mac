#!/bin/bash
# Installs npm packages, builds web assets, creates ios/ if missing, and syncs Capacitor.
set -euo pipefail
# shellcheck source=ci/common.sh
. "$(dirname "$0")/common.sh"

node_major="$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)"
if [ "$node_major" -lt 24 ]; then
  echo "::warning::Node.js $(node -v 2>/dev/null || echo missing) detected. Capacitor 9 requires Node.js 24 or newer."
fi

if [ -f package-lock.json ]; then
  npm ci
else
  npm install --no-audit --no-fund
fi

has_build="$(node -e 'const p = require("./package.json"); console.log(p.scripts && p.scripts.build ? "yes" : "no")')"
if [ "$has_build" = yes ]; then
  npm run build
fi

if [ ! -d "$IOS_DIR/App.xcodeproj" ] && [ ! -d "$IOS_DIR/App.xcworkspace" ]; then
  npx cap add ios
fi

sync_log="$TEMP/cap-sync-$RUN.log"
npx cap sync ios 2>&1 | tee "$sync_log"
if grep -q "does not have a Package.swift" "$sync_log"; then
  echo "::warning title=Plugin skipped by Swift Package Manager::One or more Capacitor plugins do not include Package.swift and will not be compiled into the iOS app. Update the plugin or switch the iOS project to CocoaPods."
fi
rm -f "$sync_log"

if [ -f "$IOS_DIR/Podfile" ]; then
  (cd "$IOS_DIR" && pod install)
fi

detect_xcode_container
xcodebuild -list "$XCODE_FLAG" "$XCODE_PATH" >/dev/null 2>&1 || true
echo "Prepared $XCODE_PATH"
