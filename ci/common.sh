# shellcheck shell=bash disable=SC2034
# Shared helpers for the scripts in ci/. Works with the bash every Mac ships (3.2).

KEEP="${CI_KEEP:-${RUNNER_WORKSPACE:-$PWD/build}/capacitor-ios}"
TEMP="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
TEMP="${TEMP%/}"
# Unique per run, attempt, and job so parallel runners on one self-hosted Mac do not collide.
RUN="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-${GITHUB_JOB:-job}"
KEYCHAIN="$TEMP/ios-build-$RUN.keychain-db"
PROFILES="${CI_PROFILES:-$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles}"
IOS_DIR="${CI_IOS_DIR:-ios/App}"
IOS_SCHEME="${CI_SCHEME:-App}"

stop() {
  local title="$1" text="$2"
  echo "::error title=$title::${text%%$'\n'*}"
  printf '\n%s\n\n%s\n' "$title" "$text" >&2
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then printf '### %s\n\n%s\n' "$title" "$text" >> "$GITHUB_STEP_SUMMARY"; fi
  exit 1
}

tell() { if [ -n "${GITHUB_ENV:-}" ]; then echo "$1=$2" >> "$GITHUB_ENV"; else echo "$1=$2"; fi; }

listed_keychains() { security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//'; }

LIST_LOCK="${TMPDIR:-/tmp}/ios-build-list.lock"
LIST_LOCKED=0
lock_list() {
  local tries=0
  until mkdir "$LIST_LOCK" 2>/dev/null || [ "$tries" -ge 100 ]; do
    tries=$((tries + 1))
    sleep 0.1
  done
  if [ "$tries" -lt 100 ]; then
    LIST_LOCKED=1
  fi
}
unlock_list() {
  if [ "${LIST_LOCKED:-0}" = 1 ]; then
    rmdir "$LIST_LOCK" 2>/dev/null || true
    LIST_LOCKED=0
  fi
}

# Reads the app's bundle ID from CI_BUNDLE_ID, capacitor.config.*, or the Xcode project.
bundle_id() {
  if [ -n "${CI_BUNDLE_ID:-}" ]; then printf '%s' "$CI_BUNDLE_ID"; return; fi
  if [ -f capacitor.config.json ]; then
    python3 -c 'import json; print(json.load(open("capacitor.config.json")).get("appId", ""), end="")'
    return
  fi
  for cfg in capacitor.config.ts capacitor.config.js capacitor.config.mjs; do
    if [ -f "$cfg" ]; then
      python3 -c 'import re, sys; m = re.search(r"appId\s*:\s*[\"\x27]([^\"\x27]+)[\"\x27]", open(sys.argv[1]).read()); print(m.group(1) if m else "", end="")' "$cfg"
      return
    fi
  done
  if [ -f "$IOS_DIR/App.xcodeproj/project.pbxproj" ]; then
    sed -n 's/.*PRODUCT_BUNDLE_IDENTIFIER = \([^;]*\);/\1/p' "$IOS_DIR/App.xcodeproj/project.pbxproj" | tr -d '"' | head -1
  fi
}

# Sets XCODE_FLAG (-workspace or -project) and XCODE_PATH for SPM or CocoaPods Capacitor projects.
detect_xcode_container() {
  if [ -f "$IOS_DIR/Podfile" ] && [ -d "$IOS_DIR/App.xcworkspace" ]; then
    XCODE_FLAG="-workspace"
    XCODE_PATH="$IOS_DIR/App.xcworkspace"
  elif [ -d "$IOS_DIR/App.xcodeproj" ]; then
    XCODE_FLAG="-project"
    XCODE_PATH="$IOS_DIR/App.xcodeproj"
  else
    stop "No iOS project found in $IOS_DIR" "Run ci/prepare.sh (or \`npx cap add ios\`) before building."
  fi
}
