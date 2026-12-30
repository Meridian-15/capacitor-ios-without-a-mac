#!/bin/bash
# Tests ci/common.sh, ci/secrets.sh, ci/sign-in.sh, ci/clean.sh, ci/xcode.sh, ci/prepare.sh,
# ci/simulator.sh, ci/unsigned.sh, ci/archive.sh, and ci/upload.sh offline (no Xcode or simulator needed).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
box="$(mktemp -d "${TMPDIR:-/tmp}/cap-selftest.XXXXXX")"
trap 'rm -rf "${box:?}"' EXIT
before="$(security list-keychains -d user)"
openssl=/usr/bin/openssl

certificate() {
  printf '[req]\ndistinguished_name=d\nx509_extensions=x\nprompt=no\n[d]\nCN=Apple Distribution: %s (TEAM123456)\n[x]\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\nbasicConstraints=CA:false\n' "$1" > "$box/$1.cnf"
  "$openssl" req -x509 -newkey rsa:2048 -nodes -days 30 -config "$box/$1.cnf" -keyout "$box/$1.key" -out "$box/$1.pem" 2>/dev/null
  "$openssl" x509 -in "$box/$1.pem" -outform der -out "$box/$1.der"
  "$openssl" pkcs12 -export -inkey "$box/$1.key" -in "$box/$1.pem" -out "$box/$1.p12" -passout pass:right
}
profile() {
  local extra=""
  if [ "${6:-}" = "push" ]; then extra="<key>aps-environment</key><string>production</string>"; fi
  cat > "$box/$1.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>Name</key><string>Profile $1</string><key>UUID</key><string>$(uuidgen)</string><key>ExpirationDate</key><date>$3</date>
<key>IsXcodeManaged</key><${5:-false}/>
<key>TeamIdentifier</key><array><string>TEAM123456</string></array><key>DeveloperCertificates</key><array><data>$(base64 < "$box/$4.der")</data></array>
<key>Entitlements</key><dict><key>application-identifier</key><string>TEAM123456.$2</string><key>get-task-allow</key><false/>$extra</dict></dict></plist>
PLIST
  "$openssl" smime -sign -nodetach -binary -outform der -signer "$box/$4.pem" -inkey "$box/$4.key" -in "$box/$1.plist" -out "$box/$1.mobileprovision" 2>/dev/null
}
certificate ours & certificate other & wait
profile good com.example.capacitorios 2099-01-01T00:00:00Z ours
profile goodpush com.example.capacitorios 2099-01-01T00:00:00Z ours false push
profile old com.example.capacitorios 2020-01-01T00:00:00Z ours
profile elsewhere com.example.other 2099-01-01T00:00:00Z ours
profile managed com.example.capacitorios 2099-01-01T00:00:00Z ours true
profile stranger com.example.capacitorios 2099-01-01T00:00:00Z other
"$openssl" pkcs12 -export -nokeys -in "$box/ours.pem" -out "$box/nokey.p12" -passout pass:right

# Simulate GNU base64 line wrapping (76 columns) from Linux / Windows Git Bash.
code() { if [ -n "$1" ]; then base64 < "$box/$1" | fold -w 76; fi; }
run() {
  local at="$box/$1"; shift
  mkdir -p "$at/temp" "$at/keep" "$at/profiles"
  GITHUB_RUN_ID="self${at##*/}" GITHUB_RUN_ATTEMPT=1 GITHUB_JOB="signjob" RUNNER_TEMP="$at/temp" CI_KEEP="$at/keep" CI_PROFILES="$at/profiles" \
    GITHUB_ENV="$at/env" GITHUB_STEP_SUMMARY="$at/summary" "$@" > "$at/log" 2>&1
}
ok() { echo "ok      $1"; }
no() { printf 'NOT OK  %s\n%s\n' "$1" "$(sed 's/^/        /' "${2:-/dev/null}")"; touch "$box/failed"; }
refuses() {
  if CERTIFICATE_P12="$(code "$3")" CERTIFICATE_PASSWORD="$4" PROVISIONING_PROFILE="$(code "$5")" run "$2" ci/sign-in.sh; then no "$1: it went on" "$box/$2/log"
  elif grep -q "$6" "$box/$2/log" && grep -q "$6" "$box/$2/summary"; then ok "$1"; else no "$1: it said something else" "$box/$2/log"; fi
  run "$2" ci/clean.sh after || no "$1: cleaning up failed" "$box/$2/log"
}
signs() { cp /bin/echo "$1/tool" && codesign --force --sign "$2" --keychain "$3" "$1/tool" 2>&1; }

works() {
  local at="$box/works" chain identity said leftover
  CERTIFICATE_P12="$(code ours.p12)" CERTIFICATE_PASSWORD=right PROVISIONING_PROFILE="$(code good.mobileprovision)" run works ci/sign-in.sh || { no "wrapped base64: it signs" "$at/log"; return; }
  chain="$at/temp/ios-build-selfworks-1-signjob.keychain-db"
  if [ -e "$chain" ]; then ok "keychain name includes GITHUB_JOB"; else no "keychain name missing GITHUB_JOB" "$at/log"; fi
  leftover="$(find "$at/temp" -type f \( -name '*.p12' -o -name '*.mobileprovision' -o -name '*.plist' \))"
  if [ -z "$leftover" ]; then ok "sign-in.sh deletes decoded temp files on exit"; else no "decoded temp files left behind: $leftover"; fi
  identity="$(sed -n 's/^SIGN_IDENTITY=//p' "$at/env")"
  if said="$(signs "$at" "$identity" "$chain")" && codesign --verify "$at/tool"; then ok "wrapped base64: it signs"; else no "wrapped base64: it signs. $said" "$at/log"; fi
  said="$(security show-keychain-info "$chain" 2>&1)"
  if [[ "$said" == *timeout=21600s* ]]; then ok "the keychain stays open for six hours"; else no "the keychain stays open for six hours"; fi
  if [ "$(find "$at/profiles" -name '*.mobileprovision' | wc -l | tr -d ' ')" = 1 ] && grep -q '^SIGN_METHOD=app-store-connect$' "$at/env"; then ok "the profile lies where Xcode looks"; else no "the profile lies where Xcode looks" "$at/env"; fi
  run works ci/clean.sh after || no "cleaning up" "$at/log"
  if [ -z "$(find "$at/temp" "$at/profiles" "$at/keep" -type f)" ]; then ok "nothing is left"; else no "nothing is left: $(find "$at/temp" "$at/profiles" "$at/keep" -type f)"; fi
}

push_entitlement_check() {
  local at="$box/pushent"
  mkdir -p "$at/ios/App/App.xcodeproj" "$at/ios/App/App"
  cat > "$at/ios/App/App/App.entitlements" <<'ENT'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>aps-environment</key><string>production</string></dict></plist>
ENT
  cat > "$at/ios/App/App.xcodeproj/project.pbxproj" <<'PBX'
// !$*UTF8*$!
{
	archiveVersion = 1;
	objectVersion = 54;
	objects = {
		504EC3031FED79650016851F /* App */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 504EC3181FED79650016851F;
			name = App;
			productType = "com.apple.product-type.application";
		};
		504EC3171FED79650016851F /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_ENTITLEMENTS = App/App.entitlements;
				PRODUCT_BUNDLE_IDENTIFIER = com.example.capacitorios;
			};
			name = Release;
		};
		504EC3181FED79650016851F = {
			isa = XCConfigurationList;
			buildConfigurations = (
				504EC3171FED79650016851F,
			);
		};
	};
}
PBX
  if CI_IOS_DIR="$at/ios/App" CERTIFICATE_P12="$(code ours.p12)" CERTIFICATE_PASSWORD=right PROVISIONING_PROFILE="$(code good.mobileprovision)" run pushent_no ci/sign-in.sh; then
    no "push entitlements missing from profile: it went on" "$box/pushent_no/log"
  elif grep -q "missing Push Notifications" "$box/pushent_no/log"; then
    ok "sign-in.sh catches missing aps-environment in profile"
  else
    no "sign-in.sh push error unexpected" "$box/pushent_no/log"
  fi
  run pushent_no ci/clean.sh after || true

  if CI_IOS_DIR="$at/ios/App" CERTIFICATE_P12="$(code ours.p12)" CERTIFICATE_PASSWORD=right PROVISIONING_PROFILE="$(code goodpush.mobileprovision)" run pushent_ok ci/sign-in.sh; then
    ok "sign-in.sh accepts profile with aps-environment"
  else
    no "sign-in.sh rejected valid push profile" "$box/pushent_ok/log"
  fi
  run pushent_ok ci/clean.sh after || true
}

xcodes() {
  local at="$box/xcodes" one name; mkdir -p "$at/apps"
  for one in 26.6 27.1 27.2 "27.3 Release_Candidate"; do
    name="$at/apps/Xcode_${one// /_}.app"; mkdir -p "$name/Contents/Developer"
    plutil -create xml1 "$name/Contents/version.plist" && plutil -insert CFBundleShortVersionString -string "${one%% *}" "$name/Contents/version.plist"
  done
  ln -s "$at/apps/Xcode_27.3_Release_Candidate.app" "$at/apps/Xcode_27.3.app"
  if CI_APPLICATIONS="$at/apps" run xcodes ci/xcode.sh 27 && grep -q 'Xcode_27.2.app/Contents/Developer' "$at/env"; then ok "it takes the newest finished Xcode 27"; else no "it takes the newest finished Xcode 27" "$at/log"; fi
  if CI_APPLICATIONS="$at/apps" run xcodes ci/xcode.sh 28; then no "no Xcode 28: it says so"; elif grep -q "There's no Xcode 28 on this Mac" "$at/log"; then ok "no Xcode 28: it says so"; else no "no Xcode 28: it says so" "$at/log"; fi
}

secrets_check() {
  if CERTIFICATE_P12=a CERTIFICATE_PASSWORD=b PROVISIONING_PROFILE=c run upload ci/secrets.sh upload; then no 'nothing for TestFlight: it names all three' "$box/upload/log"
  elif grep -q 'missing: APP_STORE_KEY, APP_STORE_KEY_ID, APP_STORE_ISSUER_ID$' "$box/upload/log" && run upload env CERTIFICATE_P12=a CERTIFICATE_PASSWORD=b PROVISIONING_PROFILE=c ci/secrets.sh; then ok 'nothing for TestFlight: it names all three'
  else no 'nothing for TestFlight: it names all three' "$box/upload/log"; fi

  if ! grep -q 'base64 -i' ci/secrets.sh ci/sign-in.sh && grep -q 'base64 <' ci/secrets.sh; then
    ok "secrets.sh uses portable base64 < syntax"
  else
    no "secrets.sh or sign-in.sh still mentions base64 -i"
  fi
}

upload_check() {
  local at="$box/upcheck"
  mkdir -p "$at/bin" "$at/repo/build"
  cp -R ci "$at/repo/"
  printf 'fake-ipa' > "$at/repo/build/App.ipa"
  cat > "$at/bin/xcrun" <<'FAKE'
#!/bin/bash
printf 'ARGS:%s\n' "$*"
printf 'KEYFILE:%s\n' "$(ls -1 "$API_PRIVATE_KEYS_DIR")"
if grep -q $'\r' "$API_PRIVATE_KEYS_DIR"/*.p8; then
  echo "HAS_CR=yes"
else
  echo "HAS_CR=no"
fi
FAKE
  chmod +x "$at/bin/xcrun"

  if (cd "$at/repo" && PATH="$at/bin:$PATH" APP_STORE_KEY="LS0tLS1CRUdJTiBQUklWQVRFIEtFWS0tLS0t" APP_STORE_KEY_ID="ABC1234567" APP_STORE_ISSUER_ID="00000000-0000-0000-0000-000000000000" run upcheck_b64 ci/upload.sh); then
    no "upload.sh refuses base64 .p8: it went on" "$box/upcheck_b64/log"
  elif grep -q "isn't a raw .p8 private key" "$box/upcheck_b64/log"; then
    ok "upload.sh refuses base64 .p8 in plain words"
  else
    no "upload.sh base64 error unexpected" "$box/upcheck_b64/log"
  fi

  local cr_key
  cr_key="$(printf '%s\r\n%s\r\n%s\r\n' '-----BEGIN PRIVATE KEY-----' 'FAKEBODY' '-----END PRIVATE KEY-----')"
  if (cd "$at/repo" && PATH="$at/bin:$PATH" APP_STORE_KEY="$cr_key" APP_STORE_KEY_ID=$'  ABC1234567 \n' APP_STORE_ISSUER_ID=$'  11111111-2222-3333-4444-555555555555 \r\n' run upcheck_ok ci/upload.sh); then
    if grep -q 'ARGS:altool --upload-package build/App.ipa --api-key ABC1234567 --api-issuer 11111111-2222-3333-4444-555555555555$' "$box/upcheck_ok/log" \
      && grep -q 'KEYFILE:AuthKey_ABC1234567.p8$' "$box/upcheck_ok/log" \
      && grep -q 'HAS_CR=no$' "$box/upcheck_ok/log"; then
      ok "upload.sh strips CR and trims key/issuer IDs"
    else
      no "upload.sh output unexpected" "$box/upcheck_ok/log"
    fi
  else
    no "upload.sh valid CRLF key failed" "$box/upcheck_ok/log"
  fi
}

pbxpatch_and_archive() {
  local at="$box/pbxpatch"
  mkdir -p "$at/ios/App/My App.xcodeproj" "$at/ios/App/App" "$at/bin" "$at/out"
  cat > "$at/ios/App/App/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
  cat > "$at/ios/App/My App.xcodeproj/project.pbxproj" <<'PBX'
// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {
	};
	objectVersion = 54;
	objects = {
		111111111111111111111111 /* NotificationService */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 111111111111111111111113;
			name = NotificationService;
			productType = "com.apple.product-type.app-extension";
		};
		111111111111111111111112 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_STYLE = Automatic;
				PRODUCT_BUNDLE_IDENTIFIER = com.example.ext;
			};
			name = Release;
		};
		111111111111111111111113 = {
			isa = XCConfigurationList;
			buildConfigurations = (
				111111111111111111111112,
			);
		};
		504EC3031FED79650016851F /* App */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 504EC3181FED79650016851F /* Build configuration list for PBXNativeTarget "App" */;
			name = App;
			productName = "My App";
			productType = "com.apple.product-type.application";
		};
		504EC3151FED79650016851F /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_IDENTITY = "iPhone Developer";
				IPHONEOS_DEPLOYMENT_TARGET = 16.0;
			};
			name = Release;
		};
		504EC3171FED79650016851F = {
			isa = XCBuildConfiguration;
			buildSettings = {
				"CODE_SIGN_STYLE" = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				INFOPLIST_FILE = App/Info.plist;
				IPHONEOS_DEPLOYMENT_TARGET = 16.0;
				MARKETING_VERSION = 1.0;
				PROVISIONING_PROFILE = "old-profile";
				PRODUCT_BUNDLE_IDENTIFIER = com.getcapacitor.App;
			};
			name = Release;
		};
		504EC3181FED79650016851F /* Build configuration list for PBXNativeTarget "App" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				504EC3171FED79650016851F /* Release */,
			);
			defaultConfigurationName = Release;
		};
	};
	rootObject = 504EC2FC1FED79650016851F /* Project object */;
}
PBX

  # 1. Patch-only check: spaced .xcodeproj, hyphenated bundle ID, comment-less config, legacy PROVISIONING_PROFILE removed, Info.plist literal CFBundleVersion updated.
  cp "$at/ios/App/My App.xcodeproj/project.pbxproj" "$at/pbx.orig"
  cp "$at/ios/App/App/Info.plist" "$at/info.orig"
  if CI_IOS_DIR="$at/ios/App" CI_PATCH_ONLY=1 CI_BUILD_NUMBER=105 CI_MARKETING_VERSION=2.3.0 SIGN_IDENTITY=AABBCCDD SIGN_TEAM=TEAM123456 SIGN_PROFILE=UUID-1234 SIGN_BUNDLE_ID=com.my-company.my-app SIGN_METHOD=app-store-connect GITHUB_RUN_NUMBER=42 GITHUB_RUN_ATTEMPT=1 run pbxpatch ci/archive.sh; then
    local pbx="$at/ios/App/My App.xcodeproj/project.pbxproj"
    local info="$at/ios/App/App/Info.plist"
    if plutil -lint "$pbx" >/dev/null \
      && grep -q 'PROVISIONING_PROFILE_SPECIFIER = "UUID-1234";' "$pbx" \
      && ! grep -q 'PROVISIONING_PROFILE =' "$pbx" \
      && grep -q 'CODE_SIGN_STYLE = Manual;' "$pbx" \
      && grep -q 'PRODUCT_BUNDLE_IDENTIFIER = "com.my-company.my-app";' "$pbx" \
      && grep -q 'CURRENT_PROJECT_VERSION = "105";' "$pbx" \
      && grep -q 'MARKETING_VERSION = "2.3.0";' "$pbx" \
      && grep -q 'PRODUCT_BUNDLE_IDENTIFIER = com.example.ext;' "$pbx" \
      && grep -q 'CODE_SIGN_IDENTITY = "iPhone Developer";' "$pbx" \
      && [ "$(plutil -extract CFBundleVersion raw "$info")" = "105" ] \
      && [ "$(plutil -extract CFBundleShortVersionString raw "$info")" = "2.3.0" ]; then
      ok "archive.sh patches spaced xcodeproj, hyphenated bundle ID, and literal Info.plist versions"
    else
      no "archive.sh pbxproj/Info.plist output unexpected" "$pbx"
    fi
  else
    no "archive.sh pbxproj patcher failed" "$at/log"
  fi

  # 2. Full archive flow with stubbed xcodebuild: spaced .ipa exported and project files restored on EXIT.
  cp "$at/pbx.orig" "$at/ios/App/My App.xcodeproj/project.pbxproj"
  cp "$at/info.orig" "$at/ios/App/App/Info.plist"
  cat > "$at/bin/xcodebuild" <<'FAKE'
#!/bin/bash
if [ "$1" = "archive" ]; then
  while [ $# -gt 0 ]; do
    if [ "$1" = "-archivePath" ]; then mkdir -p "$2/dSYMs"; touch "$2/dSYMs/My App.app.dSYM"; shift 2; continue; fi
    shift
  done
  exit 0
elif [ "$1" = "-exportArchive" ]; then
  while [ $# -gt 0 ]; do
    if [ "$1" = "-exportPath" ]; then mkdir -p "$2"; printf 'ipa-bytes' > "$2/My App.ipa"; shift 2; continue; fi
    shift
  done
  exit 0
fi
exit 0
FAKE
  chmod +x "$at/bin/xcodebuild"
  if PATH="$at/bin:$PATH" CI_IOS_DIR="$at/ios/App" CI_OUT_DIR="$at/out" CI_BUILD_NUMBER=105 CI_MARKETING_VERSION=2.3.0 SIGN_IDENTITY=AABBCCDD SIGN_TEAM=TEAM123456 SIGN_PROFILE=UUID-1234 SIGN_BUNDLE_ID=com.my-company.my-app SIGN_METHOD=app-store-connect run archfull ci/archive.sh; then
    if [ -s "$at/out/App.ipa" ] && [ -s "$at/out/dSYMs.zip" ] \
      && cmp -s "$at/pbx.orig" "$at/ios/App/My App.xcodeproj/project.pbxproj" \
      && cmp -s "$at/info.orig" "$at/ios/App/App/Info.plist"; then
      ok "archive.sh exports spaced .ipa + dSYMs and restores pbxproj/Info.plist on exit"
    else
      no "archive.sh restore or output mismatch" "$box/archfull/log"
    fi
  else
    no "archive.sh full stubbed run failed" "$box/archfull/log"
  fi
}

bundleid_and_preflight_check() {
  local got at="$box/bid"
  got="$(. ci/common.sh && bundle_id)"
  if [ "$got" = "com.example.capacitorios" ]; then
    ok "bundle_id reads capacitor.config.json"
  else
    no "bundle_id expected com.example.capacitorios, got '$got'"
  fi

  # Commented-out appId in capacitor.config.ts must be ignored
  mkdir -p "$at/tsapp"
  cat > "$at/tsapp/capacitor.config.ts" <<'TS'
const config = {
  // appId: 'com.old.commented',
  /* appId: "com.block.commented" */
  appId: 'com.real.ts-app',
  server: { url: 'https://example.com' }
};
export default config;
TS
  got="$(CI_APP_DIR="$at/tsapp" bash -c '. ci/common.sh && bundle_id')"
  if [ "$got" = "com.real.ts-app" ]; then
    ok "bundle_id ignores comments in capacitor.config.ts"
  else
    no "bundle_id ts comment test got '$got'"
  fi

  # Dynamic appId in capacitor.config.ts falls back to App target (skipping extension target before it)
  mkdir -p "$at/dyn/ios/App/App.xcodeproj" "$at/dyn/ios/App/App"
  cat > "$at/dyn/capacitor.config.ts" <<'TS'
export default { appId: process.env.APP_ID };
TS
  cat > "$at/dyn/ios/App/App.xcodeproj/project.pbxproj" <<'PBX'
// !$*UTF8*$!
{
	archiveVersion = 1;
	objectVersion = 54;
	objects = {
		000000000000000000000001 /* WidgetExtension */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 000000000000000000000003;
			name = WidgetExtension;
			productType = "com.apple.product-type.app-extension";
		};
		000000000000000000000002 = {
			isa = XCBuildConfiguration;
			buildSettings = { PRODUCT_BUNDLE_IDENTIFIER = com.real.app.widget; };
			name = Release;
		};
		000000000000000000000003 = {
			isa = XCConfigurationList;
			buildConfigurations = ( 000000000000000000000002, );
		};
		504EC3031FED79650016851F /* App */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 504EC3181FED79650016851F;
			name = App;
			productType = "com.apple.product-type.application";
		};
		504EC3171FED79650016851F = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_ENTITLEMENTS = App/App.entitlements;
				PRODUCT_BUNDLE_IDENTIFIER = com.real.mainapp;
			};
			name = Release;
		};
		504EC3181FED79650016851F = {
			isa = XCConfigurationList;
			buildConfigurations = ( 504EC3171FED79650016851F, );
		};
		999999999999999999999999 /* GoogleService-Info.plist */ = {
			isa = PBXFileReference;
			path = "App/GoogleService-Info.plist";
		};
	};
}
PBX
  got="$(CI_APP_DIR="$at/dyn" bash -c '. ci/common.sh && bundle_id')"
  if [ "$got" = "com.real.mainapp" ]; then
    ok "bundle_id falls back to App target and skips extension target"
  else
    no "bundle_id fallback expected com.real.mainapp, got '$got'"
  fi

  # check_ios_project catches missing GoogleService-Info.plist and missing entitlements file
  if CI_APP_DIR="$at/dyn" run pre_fb bash -c '. ci/common.sh && detect_xcode_container && check_ios_project'; then
    no "check_ios_project missed missing GoogleService-Info.plist" "$box/pre_fb/log"
  elif grep -q "Missing GoogleService-Info.plist" "$box/pre_fb/log"; then
    ok "check_ios_project catches missing GoogleService-Info.plist"
  else
    no "check_ios_project firebase error unexpected" "$box/pre_fb/log"
  fi

  touch "$at/dyn/ios/App/App/GoogleService-Info.plist"
  if CI_APP_DIR="$at/dyn" run pre_ent bash -c '. ci/common.sh && detect_xcode_container && check_ios_project'; then
    no "check_ios_project missed missing App.entitlements" "$box/pre_ent/log"
  elif grep -q "Missing entitlements file" "$box/pre_ent/log"; then
    ok "check_ios_project catches missing CODE_SIGN_ENTITLEMENTS file"
  else
    no "check_ios_project entitlements error unexpected" "$box/pre_ent/log"
  fi

  touch "$at/dyn/ios/App/App/App.entitlements"
  if CI_APP_DIR="$at/dyn" run pre_ok bash -c '. ci/common.sh && detect_xcode_container && check_ios_project'; then
    ok "check_ios_project passes when plist and entitlements exist"
  else
    no "check_ios_project failed when files present" "$box/pre_ok/log"
  fi
}

prepare_and_spaced_app_check() {
  local at="$box/mono"
  mkdir -p "$at/repo/apps/mobile" "$at/bin"
  cp -R ci "$at/repo/"
  touch "$at/repo/pnpm-lock.yaml"
  cat > "$at/repo/apps/mobile/package.json" <<'PKG'
{
  "name": "mobile",
  "scripts": { "build": "mkdir -p dist && echo ok > dist/index.html" },
  "dependencies": { "@capacitor/core": "8.7.2", "@capacitor/ios": "8.7.2" }
}
PKG
  cat > "$at/repo/apps/mobile/capacitor.config.json" <<'CFG'
{ "appId": "com.mono.app", "appName": "My App", "webDir": "dist" }
CFG

  # Stub pnpm, npx, pod, xcodebuild
  cat > "$at/bin/pnpm" <<'FAKE'
#!/bin/bash
echo "PNPM:$PWD:$*"
if [ "$1" = "run" ] && [ "$2" = "build" ]; then
  mkdir -p dist && echo ok > dist/index.html
fi
FAKE
  cat > "$at/bin/npx" <<'FAKE'
#!/bin/bash
echo "NPX:$PWD:$*"
if [ "$1" = "cap" ] && [ "$2" = "add" ]; then
  mkdir -p ios/App/App.xcodeproj ios/App/App.xcworkspace ios/App/Pods
  touch ios/App/Podfile
  printf 'lock1\n' > ios/App/Podfile.lock
  printf 'lock1\n' > ios/App/Pods/Manifest.lock
fi
FAKE
  cat > "$at/bin/pod" <<'FAKE'
#!/bin/bash
echo "POD_CALLED:$*"
FAKE
  cat > "$at/bin/xcodebuild" <<'FAKE'
#!/bin/bash
if [ "$1" = "-list" ]; then exit 0; fi
dd="" sdk=""
while [ $# -gt 0 ]; do
  case "$1" in
    -derivedDataPath) dd="$2"; shift 2 ;;
    -sdk) sdk="$2"; shift 2 ;;
    *) shift ;;
  esac
done
if [ "$sdk" = "iphonesimulator" ]; then
  mkdir -p "$dd/Build/Products/Debug-iphonesimulator/AppTests.app" "$dd/Build/Products/Debug-iphonesimulator/My App.app"
  plutil -create xml1 "$dd/Build/Products/Debug-iphonesimulator/My App.app/Info.plist"
  plutil -insert CFBundleIdentifier -string "com.mono.app" "$dd/Build/Products/Debug-iphonesimulator/My App.app/Info.plist"
  plutil -insert CFBundleExecutable -string "My App" "$dd/Build/Products/Debug-iphonesimulator/My App.app/Info.plist"
elif [ "$sdk" = "iphoneos" ]; then
  mkdir -p "$dd/Build/Products/Release-iphoneos/AppTests.app" "$dd/Build/Products/Release-iphoneos/My App.app"
  echo bin > "$dd/Build/Products/Release-iphoneos/My App.app/My App"
fi
FAKE
  cat > "$at/bin/xcrun" <<'FAKE'
#!/bin/bash
if [ "$1" = "simctl" ] && [ "$2" = "list" ]; then
  printf -- '-- iOS 27.2 --\n    iPhone 18 (11111111-2222-3333-4444-555555555555) (Shutdown)\n'
elif [ "$1" = "simctl" ] && [ "$2" = "io" ] && [ "$4" = "screenshot" ]; then
  printf 'PNGDATA' > "$6"
elif [ "$1" = "simctl" ] && [ "$2" = "install" ]; then
  echo "INSTALLED:$4"
fi
FAKE
  chmod +x "$at/bin/pnpm" "$at/bin/npx" "$at/bin/pod" "$at/bin/xcodebuild" "$at/bin/xcrun"

  # 1. Missing webDir fails fast when build command does not create it
  if (cd "$at/repo" && PATH="$at/bin:$PATH" CI_APP_DIR=apps/mobile CI_BUILD_CMD="true" run prep_noweb ci/prepare.sh); then
    no "prepare.sh missed missing webDir" "$box/prep_noweb/log"
  elif grep -q 'Web build folder "dist" is missing' "$box/prep_noweb/log"; then
    ok "prepare.sh fails fast when custom webDir is missing"
  else
    no "prepare.sh missing webDir error unexpected" "$box/prep_noweb/log"
  fi

  # 2. Monorepo pnpm + CocoaPods + skips redundant pod install
  if (cd "$at/repo" && PATH="$at/bin:$PATH" CI_APP_DIR=apps/mobile CI_PACKAGE_MANAGER=CocoaPods run prep_mono ci/prepare.sh); then
    if grep -q 'PNPM:.*install --frozen-lockfile' "$box/prep_mono/log" \
      && grep -q 'NPX:.*cap add ios --packagemanager CocoaPods' "$box/prep_mono/log" \
      && ! grep -q 'POD_CALLED:' "$box/prep_mono/log" \
      && grep -q 'Prepared apps/mobile/ios/App/App.xcworkspace' "$box/prep_mono/log"; then
      ok "prepare.sh supports monorepo, pnpm, custom webDir, CocoaPods flag, and skips duplicate pod install"
    else
      no "prepare.sh monorepo output unexpected" "$box/prep_mono/log"
    fi
  else
    no "prepare.sh monorepo run failed" "$box/prep_mono/log"
  fi

  # 3. simulator.sh and unsigned.sh handle spaced "My App.app" and skip "AppTests.app"
  if (cd "$at/repo" && PATH="$at/bin:$PATH" CI_APP_DIR=apps/mobile CI_SCREENSHOT_WAIT=0 run sim_space ci/simulator.sh); then
    if grep -q 'INSTALLED:.*/My App.app$' "$box/sim_space/log" && [ -s "$at/repo/build/simulator.png" ]; then
      ok "simulator.sh picks spaced My App.app and skips AppTests.app"
    else
      no "simulator.sh spaced app unexpected" "$box/sim_space/log"
    fi
  else
    no "simulator.sh spaced app failed" "$box/sim_space/log"
  fi

  if (cd "$at/repo" && PATH="$at/bin:$PATH" CI_APP_DIR=apps/mobile run uns_space ci/unsigned.sh); then
    if [ -s "$at/repo/build/App-unsigned.ipa" ] && unzip -l "$at/repo/build/App-unsigned.ipa" | grep -q 'Payload/My App.app/'; then
      ok "unsigned.sh packages spaced My App.app and skips AppTests.app"
    else
      no "unsigned.sh spaced app ipa unexpected" "$box/uns_space/log"
    fi
  else
    no "unsigned.sh spaced app failed" "$box/uns_space/log"
  fi
}

refuses 'no secrets: it names all three' none '' '' '' 'CERTIFICATE_P12, CERTIFICATE_PASSWORD, PROVISIONING_PROFILE' &
refuses 'one secret missing: it names that one' one ours.p12 '' good.mobileprovision 'missing: CERTIFICATE_PASSWORD$' &
refuses 'a wrong password' wrong ours.p12 wrong good.mobileprovision "can't open the certificate" &
refuses 'a certificate without its key' nokey nokey.p12 right good.mobileprovision 'private key is missing' &
refuses 'an expired profile' expired ours.p12 right old.mobileprovision 'profile has expired' &
refuses 'a profile for another app' elsewhere ours.p12 right elsewhere.mobileprovision "It's for com.example.other" &
refuses 'a profile that Xcode manages' managed ours.p12 right managed.mobileprovision 'Xcode manages this profile' &
refuses 'a profile for another certificate' stranger ours.p12 right stranger.mobileprovision "don't belong together" &
refuses 'something that is no profile' junk ours.p12 right ours.der "isn't a profile" &
secrets_check & upload_check & works & push_entitlement_check & xcodes & pbxpatch_and_archive & bundleid_and_preflight_check & prepare_and_spaced_app_check &
wait
if [ "$(security list-keychains -d user)" = "$before" ]; then ok "macOS's list of keychains is as it was"; else no "macOS's list of keychains is as it was. It was: $before"; fi
if [ -e "$box/failed" ]; then exit 1; fi
