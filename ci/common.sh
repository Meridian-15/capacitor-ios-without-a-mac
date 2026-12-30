# shellcheck shell=bash disable=SC2034
# Shared helpers for the scripts in ci/. Works with the bash every Mac ships (3.2).

KEEP="${CI_KEEP:-${RUNNER_WORKSPACE:-$PWD/build}/capacitor-ios}"
TEMP="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
TEMP="${TEMP%/}"
# Unique per run, attempt, and job so parallel runners on one self-hosted Mac do not collide.
RUN="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-${GITHUB_JOB:-job}"
KEYCHAIN="$TEMP/ios-build-$RUN.keychain-db"
PROFILES="${CI_PROFILES:-$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles}"
APP_DIR="${CI_APP_DIR:-.}"
APP_DIR="${APP_DIR%/}"
if [ -z "$APP_DIR" ]; then APP_DIR="."; fi
if [ -n "${CI_IOS_DIR:-}" ]; then
  IOS_DIR="${CI_IOS_DIR%/}"
elif [ "$APP_DIR" = "." ]; then
  IOS_DIR="ios/App"
else
  IOS_DIR="$APP_DIR/ios/App"
fi
OUT_DIR="${CI_OUT_DIR:-build}"
OUT_DIR="${OUT_DIR%/}"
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

# Sets XCODE_FLAG (-workspace or -project), XCODE_PATH, and XCODE_PROJ for SPM or CocoaPods projects.
detect_xcode_container() {
  local proj="" ws="" item=""
  if [ -d "$IOS_DIR/$IOS_SCHEME.xcodeproj" ]; then
    proj="$IOS_DIR/$IOS_SCHEME.xcodeproj"
  elif [ -d "$IOS_DIR/App.xcodeproj" ]; then
    proj="$IOS_DIR/App.xcodeproj"
  else
    for item in "$IOS_DIR"/*.xcodeproj; do
      if [ -d "$item" ]; then proj="$item"; break; fi
    done
  fi
  XCODE_PROJ="$proj"

  if [ -f "$IOS_DIR/Podfile" ]; then
    if [ -d "$IOS_DIR/$IOS_SCHEME.xcworkspace" ]; then
      ws="$IOS_DIR/$IOS_SCHEME.xcworkspace"
    elif [ -d "$IOS_DIR/App.xcworkspace" ]; then
      ws="$IOS_DIR/App.xcworkspace"
    else
      for item in "$IOS_DIR"/*.xcworkspace; do
        if [ -d "$item" ]; then ws="$item"; break; fi
      done
    fi
  fi

  if [ -n "$ws" ]; then
    XCODE_FLAG="-workspace"
    XCODE_PATH="$ws"
  elif [ -n "$proj" ]; then
    XCODE_FLAG="-project"
    XCODE_PATH="$proj"
  else
    stop "No iOS project found in $IOS_DIR" "Run ci/prepare.sh (or \`npx cap add ios\`) before building."
  fi
}

# Finds the built .app bundle in a Products directory, handling spaces and skipping *Tests.app.
find_app_bundle() {
  local dir="$1" item="" fallback=""
  if [ -d "$dir/$IOS_SCHEME.app" ]; then
    printf '%s' "$dir/$IOS_SCHEME.app"
    return
  fi
  for item in "$dir"/*.app; do
    [ -d "$item" ] || continue
    case "${item##*/}" in
      *Tests.app | *UITests.app) continue ;;
      *) fallback="$item"; break ;;
    esac
  done
  printf '%s' "$fallback"
}

_bundle_id_from_ts() {
  python3 - "$1" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
out, i, n = [], 0, len(text)
while i < n:
    c = text[i]
    if c in ("'", '"', "`"):
        q = c
        out.append(c); i += 1
        while i < n:
            if text[i] == "\\" and i + 1 < n:
                out.append(text[i:i+2]); i += 2
            elif text[i] == q:
                out.append(q); i += 1; break
            else:
                out.append(text[i]); i += 1
    elif text[i:i+2] == "//":
        while i < n and text[i] != "\n": i += 1
    elif text[i:i+2] == "/*":
        i += 2
        while i < n and text[i:i+2] != "*/": i += 1
        i += 2
    else:
        out.append(c); i += 1
clean = "".join(out)
m = re.search(r'(?:["\']?appId["\']?)\s*:\s*["\'`]([^"\'`$]+)["\'`]', clean)
if m:
    print(m.group(1).strip(), end="")
PY
}

# Reads the app's bundle ID from CI_BUNDLE_ID, capacitor.config.*, or the app target in project.pbxproj.
bundle_id() {
  local val="" cfg="" pbx=""
  if [ -n "${CI_BUNDLE_ID:-}" ]; then printf '%s' "$CI_BUNDLE_ID"; return; fi

  if [ -f "$APP_DIR/capacitor.config.json" ]; then
    val="$(python3 -c 'import json, sys; v = json.load(open(sys.argv[1], encoding="utf-8")).get("appId", ""); print(v.strip() if isinstance(v, str) else "", end="")' "$APP_DIR/capacitor.config.json" 2>/dev/null || true)"
    if [ -n "$val" ]; then printf '%s' "$val"; return; fi
  fi

  for cfg in "$APP_DIR"/capacitor.config.ts "$APP_DIR"/capacitor.config.js "$APP_DIR"/capacitor.config.mjs "$APP_DIR"/capacitor.config.cjs; do
    if [ -f "$cfg" ]; then
      val="$(_bundle_id_from_ts "$cfg" 2>/dev/null || true)"
      if [ -n "$val" ]; then printf '%s' "$val"; return; fi
    fi
  done

  if [ -z "${XCODE_PROJ:-}" ] && [ -d "$IOS_DIR" ]; then
    local item=""
    if [ -d "$IOS_DIR/$IOS_SCHEME.xcodeproj" ]; then XCODE_PROJ="$IOS_DIR/$IOS_SCHEME.xcodeproj"
    elif [ -d "$IOS_DIR/App.xcodeproj" ]; then XCODE_PROJ="$IOS_DIR/App.xcodeproj"
    else
      for item in "$IOS_DIR"/*.xcodeproj; do
        if [ -d "$item" ]; then XCODE_PROJ="$item"; break; fi
      done
    fi
  fi
  pbx="${XCODE_PROJ:-$IOS_DIR/App.xcodeproj}/project.pbxproj"
  if [ -f "$pbx" ]; then
    python3 - "$pbx" "$IOS_SCHEME" <<'PY' 2>/dev/null || true
import json, subprocess, sys
pbx, scheme = sys.argv[1], sys.argv[2]
proj = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", pbx]).decode())
objs = proj["objects"]
target = None
for o in objs.values():
    if o.get("isa") == "PBXNativeTarget" and o.get("name") == scheme:
        target = o; break
if target is None:
    for o in objs.values():
        if o.get("isa") == "PBXNativeTarget" and o.get("productType") == "com.apple.product-type.application":
            target = o; break
if target is None:
    sys.exit(0)
cfg_ids = objs[target["buildConfigurationList"]]["buildConfigurations"]
cfgs = [objs[cid] for cid in cfg_ids if cid in objs]
cfgs.sort(key=lambda c: 0 if c.get("name") == "Release" else 1)
for c in cfgs:
    bid = c.get("buildSettings", {}).get("PRODUCT_BUNDLE_IDENTIFIER", "")
    if isinstance(bid, str) and bid and "$(" not in bid:
        print(bid.strip(), end="")
        sys.exit(0)
PY
  fi
}

# Returns the app target's CODE_SIGN_ENTITLEMENTS path if configured and present on disk.
app_entitlements_file() {
  local pbx="${XCODE_PROJ:-$IOS_DIR/App.xcodeproj}/project.pbxproj"
  if [ ! -f "$pbx" ]; then return; fi
  python3 - "$pbx" "$IOS_DIR" "$IOS_SCHEME" <<'PY' 2>/dev/null || true
import json, os, subprocess, sys
pbx, ios_dir, scheme = sys.argv[1], sys.argv[2], sys.argv[3]
proj = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", pbx]).decode())
objs = proj["objects"]
target = None
for o in objs.values():
    if o.get("isa") == "PBXNativeTarget" and o.get("name") == scheme:
        target = o; break
if target is None:
    for o in objs.values():
        if o.get("isa") == "PBXNativeTarget" and o.get("productType") == "com.apple.product-type.application":
            target = o; break
if target is None:
    sys.exit(0)
cfg_ids = objs[target["buildConfigurationList"]]["buildConfigurations"]
cfgs = [objs[cid] for cid in cfg_ids if cid in objs]
cfgs.sort(key=lambda c: 0 if c.get("name") == "Release" else 1)
for c in cfgs:
    ent = c.get("buildSettings", {}).get("CODE_SIGN_ENTITLEMENTS", "")
    if isinstance(ent, str) and ent and "$(" not in ent:
        full = os.path.join(ios_dir, ent)
        if os.path.isfile(full):
            print(full, end="")
            sys.exit(0)
PY
}

_check_ios_project_py() {
  python3 - "$1" "$2" "$3" <<'PY'
import json, os, subprocess, sys
pbx, ios_dir, scheme = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    proj = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", pbx]).decode())
except Exception:
    sys.exit(0)
objs = proj.get("objects", {})

# 1. Check referenced GoogleService-Info.plist
refs_firebase = False
for o in objs.values():
    if o.get("isa") == "PBXFileReference":
        p = str(o.get("path", ""))
        n = str(o.get("name", ""))
        if os.path.basename(p) == "GoogleService-Info.plist" or n == "GoogleService-Info.plist":
            refs_firebase = True
            break
if refs_firebase:
    found = False
    for root, _, files in os.walk(ios_dir):
        if "GoogleService-Info.plist" in files:
            found = True
            break
    if not found:
        print("FIREBASE:project.pbxproj references GoogleService-Info.plist, but it is not in " + ios_dir + ". If you gitignored it, store it as a base64 GitHub secret and decode it before ci/prepare.sh.")
        sys.exit(0)

# 2. Check CODE_SIGN_ENTITLEMENTS on the app target
target = None
for o in objs.values():
    if o.get("isa") == "PBXNativeTarget" and o.get("name") == scheme:
        target = o; break
if target is None:
    for o in objs.values():
        if o.get("isa") == "PBXNativeTarget" and o.get("productType") == "com.apple.product-type.application":
            target = o; break
if target:
    cfg_ids = objs[target["buildConfigurationList"]]["buildConfigurations"]
    for cid in cfg_ids:
        ent = objs.get(cid, {}).get("buildSettings", {}).get("CODE_SIGN_ENTITLEMENTS", "")
        if isinstance(ent, str) and ent and "$(" not in ent:
            full = os.path.join(ios_dir, ent)
            if not os.path.isfile(full):
                print(f"ENTITLEMENTS:project.pbxproj sets CODE_SIGN_ENTITLEMENTS = {ent}, but {full} is missing from this checkout. Commit it or decode it before building.")
                sys.exit(0)
PY
}

# Pre-flight check for gitignored files referenced in project.pbxproj (Firebase plist, entitlements).
check_ios_project() {
  local pbx="${XCODE_PROJ:-$IOS_DIR/App.xcodeproj}/project.pbxproj"
  if [ ! -f "$pbx" ]; then return; fi
  local err=""
  err="$(_check_ios_project_py "$pbx" "$IOS_DIR" "$IOS_SCHEME")"
  case "$err" in
    FIREBASE:*) stop "Missing GoogleService-Info.plist" "${err#FIREBASE:}" ;;
    ENTITLEMENTS:*) stop "Missing entitlements file" "${err#ENTITLEMENTS:}" ;;
  esac
}
