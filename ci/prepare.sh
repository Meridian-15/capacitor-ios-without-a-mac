#!/bin/bash
# Installs packages, builds web assets, creates ios/ if missing, and syncs Capacitor.
set -euo pipefail
# shellcheck source=ci/common.sh
. "$(dirname "$0")/common.sh"

sync_log="$TEMP/cap-sync-$RUN.log"
trap 'rm -f "$sync_log"' EXIT

if [ ! -f "$APP_DIR/package.json" ]; then
  stop "No package.json in $APP_DIR" "Set CI_APP_DIR to your Capacitor app folder (for example apps/mobile in a monorepo)."
fi

# Check Node.js version against the project's Capacitor major version (7 -> 20+, 8 -> 22+, 9 -> 24+).
node_major="$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)"
cap_major="$(node -e '
  const fs = require("fs");
  const p = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const deps = Object.assign({}, p.dependencies, p.devDependencies);
  const raw = deps["@capacitor/core"] || deps["@capacitor/cli"] || deps["@capacitor/ios"] || "";
  const m = String(raw).match(/(\d+)/);
  console.log(m ? m[1] : "");
' "$APP_DIR/package.json" 2>/dev/null || true)"

need_node=0
case "$cap_major" in
  7) need_node=20 ;;
  8) need_node=22 ;;
  9) need_node=24 ;;
esac
if [ "$need_node" -gt 0 ] && [ "$node_major" -lt "$need_node" ]; then
  echo "::warning::Node.js $(node -v 2>/dev/null || echo missing) detected. Capacitor $cap_major requires Node.js $need_node or newer."
fi

# Detect package manager (checking both APP_DIR and repo root for monorepos).
pkg_dir="$APP_DIR"
pkg_mgr="npm"
if [ -f "$APP_DIR/pnpm-lock.yaml" ]; then pkg_mgr="pnpm"
elif [ -f "$APP_DIR/yarn.lock" ]; then pkg_mgr="yarn"
elif [ -f "$APP_DIR/bun.lock" ] || [ -f "$APP_DIR/bun.lockb" ]; then pkg_mgr="bun"
elif [ -f "$APP_DIR/package-lock.json" ]; then pkg_mgr="npm-ci"
elif [ "$APP_DIR" != "." ] && [ -f "pnpm-lock.yaml" ]; then pkg_dir="."; pkg_mgr="pnpm"
elif [ "$APP_DIR" != "." ] && [ -f "yarn.lock" ]; then pkg_dir="."; pkg_mgr="yarn"
elif [ "$APP_DIR" != "." ] && { [ -f "bun.lock" ] || [ -f "bun.lockb" ]; }; then pkg_dir="."; pkg_mgr="bun"
elif [ "$APP_DIR" != "." ] && [ -f "package-lock.json" ]; then pkg_dir="."; pkg_mgr="npm-ci"
fi

if [ -n "${CI_INSTALL_CMD:-}" ]; then
  bash -c "$CI_INSTALL_CMD"
else
  case "$pkg_mgr" in
    pnpm)
      if command -v pnpm >/dev/null 2>&1; then (cd "$pkg_dir" && pnpm install --frozen-lockfile)
      else (cd "$pkg_dir" && npx -y pnpm install --frozen-lockfile); fi ;;
    yarn) (cd "$pkg_dir" && yarn install --frozen-lockfile) ;;
    bun) (cd "$pkg_dir" && bun install --frozen-lockfile) ;;
    npm-ci) (cd "$pkg_dir" && npm ci) ;;
    *) (cd "$pkg_dir" && npm install --no-audit --no-fund) ;;
  esac
fi

if [ -n "${CI_BUILD_CMD:-}" ]; then
  (cd "$APP_DIR" && bash -c "$CI_BUILD_CMD")
else
  has_build="$(node -e 'const fs = require("fs"); const p = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); console.log(p.scripts && p.scripts.build ? "yes" : "no")' "$APP_DIR/package.json")"
  if [ "$has_build" = yes ]; then
    case "$pkg_mgr" in
      pnpm)
        if command -v pnpm >/dev/null 2>&1; then (cd "$APP_DIR" && pnpm run build)
        else (cd "$APP_DIR" && npx -y pnpm run build); fi ;;
      yarn) (cd "$APP_DIR" && yarn build) ;;
      bun) (cd "$APP_DIR" && bun run build) ;;
      *) (cd "$APP_DIR" && npm run build) ;;
    esac
  fi
fi

# Verify static webDir from capacitor.config.json exists before syncing.
if [ -f "$APP_DIR/capacitor.config.json" ]; then
  web_dir="$(python3 -c 'import json, sys; v = json.load(open(sys.argv[1], encoding="utf-8")).get("webDir", ""); print(v.strip() if isinstance(v, str) else "", end="")' "$APP_DIR/capacitor.config.json" 2>/dev/null || true)"
  if [ -n "$web_dir" ] && [ ! -d "$APP_DIR/$web_dir" ]; then
    stop "Web build folder \"$web_dir\" is missing" "capacitor.config.json sets webDir to \"$web_dir\", but $APP_DIR/$web_dir does not exist after building. Add a \"build\" script in package.json, set CI_BUILD_CMD, or update webDir."
  fi
fi

has_ios_proj=0
for item in "$IOS_DIR"/*.xcodeproj "$IOS_DIR"/*.xcworkspace; do
  if [ -d "$item" ]; then has_ios_proj=1; break; fi
done
if [ "$has_ios_proj" = 0 ]; then
  if [ -n "${CI_PACKAGE_MANAGER:-}" ]; then
    (cd "$APP_DIR" && npx cap add ios --packagemanager "$CI_PACKAGE_MANAGER")
  else
    (cd "$APP_DIR" && npx cap add ios)
  fi
fi

(cd "$APP_DIR" && npx cap sync ios) 2>&1 | tee "$sync_log"
if grep -q "does not have a Package.swift" "$sync_log"; then
  echo "::warning title=Plugin skipped by Swift Package Manager::One or more Capacitor plugins do not include Package.swift and will not be compiled into the iOS app. Update the plugin or switch the iOS project to CocoaPods (CI_PACKAGE_MANAGER=CocoaPods if ios/ is not committed)."
fi

if [ -f "$IOS_DIR/Podfile" ]; then
  need_pods=0
  if [ ! -d "$IOS_DIR/Pods" ]; then need_pods=1; fi
  if [ ! -f "$IOS_DIR/Pods/Manifest.lock" ] || [ ! -f "$IOS_DIR/Podfile.lock" ] || ! cmp -s "$IOS_DIR/Podfile.lock" "$IOS_DIR/Pods/Manifest.lock"; then
    need_pods=1
  fi
  has_ws=0
  for item in "$IOS_DIR"/*.xcworkspace; do
    if [ -d "$item" ]; then has_ws=1; break; fi
  done
  if [ "$has_ws" = 0 ]; then need_pods=1; fi
  if [ "$need_pods" = 1 ]; then
    (cd "$IOS_DIR" && pod install)
  fi
fi

detect_xcode_container
check_ios_project
xcodebuild -list "$XCODE_FLAG" "$XCODE_PATH" >/dev/null 2>&1 || true
echo "Prepared $XCODE_PATH"
