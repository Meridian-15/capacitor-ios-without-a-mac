#!/bin/bash
# Tests ci/secrets.sh, ci/sign-in.sh, ci/clean.sh, ci/xcode.sh, ci/archive.sh (pbxproj patcher),
# ci/common.sh (bundle_id), and ci/upload.sh without Xcode or a real simulator.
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
  cat > "$box/$1.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>Name</key><string>Profile $1</string><key>UUID</key><string>$(uuidgen)</string><key>ExpirationDate</key><date>$3</date>
<key>IsXcodeManaged</key><${5:-false}/>
<key>TeamIdentifier</key><array><string>TEAM123456</string></array><key>DeveloperCertificates</key><array><data>$(base64 < "$box/$4.der")</data></array>
<key>Entitlements</key><dict><key>application-identifier</key><string>TEAM123456.$2</string><key>get-task-allow</key><false/></dict></dict></plist>
PLIST
  "$openssl" smime -sign -nodetach -binary -outform der -signer "$box/$4.pem" -inkey "$box/$4.key" -in "$box/$1.plist" -out "$box/$1.mobileprovision" 2>/dev/null
}
certificate ours & certificate other & wait
profile good com.example.capacitorios 2099-01-01T00:00:00Z ours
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

  # 1. Refuses base64-encoded .p8 in plain words
  if (cd "$at/repo" && PATH="$at/bin:$PATH" APP_STORE_KEY="LS0tLS1CRUdJTiBQUklWQVRFIEtFWS0tLS0t" APP_STORE_KEY_ID="ABC1234567" APP_STORE_ISSUER_ID="00000000-0000-0000-0000-000000000000" run upcheck_b64 ci/upload.sh); then
    no "upload.sh refuses base64 .p8: it went on" "$box/upcheck_b64/log"
  elif grep -q "isn't a raw .p8 private key" "$box/upcheck_b64/log"; then
    ok "upload.sh refuses base64 .p8 in plain words"
  else
    no "upload.sh base64 error unexpected" "$box/upcheck_b64/log"
  fi

  # 2. Strips \r and trims whitespace from key ID and issuer ID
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

pbxpatch() {
  local at="$box/pbxpatch"
  mkdir -p "$at/ios/App/App.xcodeproj"
  cat > "$at/ios/App/App.xcodeproj/project.pbxproj" <<'PBX'
// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {
	};
	objectVersion = 54;
	objects = {
		504EC3031FED79650016851F /* App */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 504EC3181FED79650016851F /* Build configuration list for PBXNativeTarget "App" */;
			name = App;
			productName = App;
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
		504EC3171FED79650016851F /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				IPHONEOS_DEPLOYMENT_TARGET = 16.0;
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
  if CI_IOS_DIR="$at/ios/App" CI_PATCH_ONLY=1 CI_BUILD_NUMBER=105 SIGN_IDENTITY=AABBCCDD SIGN_TEAM=TEAM123456 SIGN_PROFILE=UUID-1234 SIGN_BUNDLE_ID=com.example.capacitorios SIGN_METHOD=app-store-connect GITHUB_RUN_NUMBER=42 GITHUB_RUN_ATTEMPT=1 run pbxpatch ci/archive.sh; then
    local pbx="$at/ios/App/App.xcodeproj/project.pbxproj"
    if plutil -lint "$pbx" >/dev/null \
      && grep -q 'PROVISIONING_PROFILE_SPECIFIER = "UUID-1234";' "$pbx" \
      && grep -q 'CODE_SIGN_STYLE = Manual;' "$pbx" \
      && grep -q 'CURRENT_PROJECT_VERSION = 105;' "$pbx" \
      && grep -q 'CODE_SIGN_IDENTITY = "iPhone Developer";' "$pbx"; then
      ok "archive.sh patches only the App target and honors CI_BUILD_NUMBER"
    else
      no "archive.sh pbxproj output unexpected" "$pbx"
    fi
  else
    no "archive.sh pbxproj patcher failed" "$at/log"
  fi
}

bundleid_check() {
  local got
  got="$(. ci/common.sh && bundle_id)"
  if [ "$got" = "com.example.capacitorios" ]; then
    ok "bundle_id reads capacitor.config.json"
  else
    no "bundle_id expected com.example.capacitorios, got '$got'"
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
secrets_check & upload_check & works & xcodes & pbxpatch & bundleid_check &
wait
if [ "$(security list-keychains -d user)" = "$before" ]; then ok "macOS's list of keychains is as it was"; else no "macOS's list of keychains is as it was. It was: $before"; fi
if [ -e "$box/failed" ]; then exit 1; fi
