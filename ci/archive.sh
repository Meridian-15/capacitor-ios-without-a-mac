#!/bin/bash
# Archives, signs, and exports build/App.ipa and build/dSYMs.zip. Run ci/sign-in.sh first.
# Sets manual signing on the App target only so Swift Package Manager targets (CapApp-SPM, Capacitor)
# never fail with "does not support provisioning profiles".
set -euo pipefail
# shellcheck source=ci/common.sh
. "$(dirname "$0")/common.sh"
: "${SIGN_IDENTITY:?Run ci/sign-in.sh first}" "${SIGN_TEAM:?}" "${SIGN_PROFILE:?}" "${SIGN_BUNDLE_ID:?}" "${SIGN_METHOD:?}"

detect_xcode_container
pbxproj="$IOS_DIR/App.xcodeproj/project.pbxproj"
if [ ! -f "$pbxproj" ]; then
  stop "Missing $pbxproj" "Run ci/prepare.sh before archiving."
fi

work="$(mktemp -d "$TEMP/cap-archive-$RUN.XXXXXX")"
cp "$pbxproj" "$work/project.pbxproj.bak"
restore() {
  if [ -f "$work/project.pbxproj.bak" ]; then
    cp "$work/project.pbxproj.bak" "$pbxproj"
  fi
  rm -rf "${work:?}"
}
trap restore EXIT

build_number="${CI_BUILD_NUMBER:-${GITHUB_RUN_NUMBER:-1}.${GITHUB_RUN_ATTEMPT:-1}}"

# Patch manual signing settings strictly onto the app target's build configurations.
python3 - "$pbxproj" "$IOS_SCHEME" "$SIGN_IDENTITY" "$SIGN_TEAM" "$SIGN_PROFILE" "$SIGN_BUNDLE_ID" "$build_number" <<'PY'
import json, re, subprocess, sys

pbx_path, scheme, identity, team, profile, bundle_id, build_num = sys.argv[1:8]
proj = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", pbx_path]).decode())
objs = proj["objects"]

target = None
for obj in objs.values():
    if obj.get("isa") == "PBXNativeTarget" and obj.get("name") == scheme:
        target = obj
        break
if target is None:
    for obj in objs.values():
        if obj.get("isa") == "PBXNativeTarget" and obj.get("productType") == "com.apple.product-type.application":
            target = obj
            break
if target is None:
    sys.exit(f"Could not find iOS application target {scheme!r} in {pbx_path}")

cfg_ids = objs[target["buildConfigurationList"]]["buildConfigurations"]
settings = {
    "CODE_SIGN_STYLE": "Manual",
    "CODE_SIGN_IDENTITY": f'"{identity}"',
    '"CODE_SIGN_IDENTITY[sdk=iphoneos*]"': f'"{identity}"',
    "DEVELOPMENT_TEAM": team,
    "PROVISIONING_PROFILE_SPECIFIER": f'"{profile}"',
    "PRODUCT_BUNDLE_IDENTIFIER": bundle_id,
    "CURRENT_PROJECT_VERSION": build_num,
}

text = open(pbx_path, "r", encoding="utf-8").read()
for cid in cfg_ids:
    pat = re.compile(rf'({re.escape(cid)}\s*/\*[^*]*\*/\s*=\s*\{{.*?buildSettings\s*=\s*\{{)(.*?)(\n\s*\}};)', re.S)
    m = pat.search(text)
    if not m:
        sys.exit(f"Could not locate buildSettings block for configuration {cid}")
    body = m.group(2)
    for k, v in settings.items():
        line_pat = re.compile(rf'(^[ \t]*){re.escape(k)}\s*=\s*[^;]*;', re.M)
        if line_pat.search(body):
            body = line_pat.sub(rf'\g<1>{k} = {v};', body, count=1)
        else:
            body += f"\n\t\t\t\t{k} = {v};"
    text = text[:m.start(2)] + body + text[m.end(2):]

open(pbx_path, "w", encoding="utf-8").write(text)
subprocess.check_call(["plutil", "-lint", pbx_path], stdout=subprocess.DEVNULL)
PY

if [ "${CI_PATCH_ONLY:-}" = 1 ]; then
  trap 'rm -rf "${work:?}"' EXIT
  exit 0
fi

mkdir -p build

xcodebuild archive "$XCODE_FLAG" "$XCODE_PATH" -scheme "$IOS_SCHEME" \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$work/App.xcarchive" -derivedDataPath "$work/derived-data"

options="$work/export.plist"
plutil -create xml1 "$options"
plutil -insert method -string "$SIGN_METHOD" "$options"
plutil -insert teamID -string "$SIGN_TEAM" "$options"
plutil -insert signingStyle -string manual "$options"
plutil -insert signingCertificate -string "$SIGN_IDENTITY" "$options"
plutil -insert provisioningProfiles -dictionary "$options"
plutil -insert "provisioningProfiles.${SIGN_BUNDLE_ID//./\\.}" -string "$SIGN_PROFILE" "$options"

xcodebuild -exportArchive -archivePath "$work/App.xcarchive" -exportPath "$work/out" -exportOptionsPlist "$options"

ipa_file="$(find "$work/out" -maxdepth 1 -name '*.ipa' | head -1)"
if [ -z "$ipa_file" ]; then
  stop "Export produced no .ipa" "xcodebuild -exportArchive finished without creating an .ipa file."
fi
mv -f "$ipa_file" build/App.ipa
ditto -c -k --keepParent "$work/App.xcarchive/dSYMs" build/dSYMs.zip
ls -lh build
