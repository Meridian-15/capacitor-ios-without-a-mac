# How do I build a Capacitor iOS app without a Mac?

Write your web app on Windows or Linux, let Capacitor generate the native iOS project, and run Xcode on GitHub Actions' free macOS runners (for public repositories). Every push builds a Capacitor 9 app for the iPhone simulator, saves a screenshot artifact, and produces an unsigned device `.ipa` with no Apple account, and once you add signing secrets the same workflow archives with Xcode 27 and uploads to TestFlight.

We're [Roomier](https://roomier.dev/mac/capacitor-ios-without-a-mac), and we rent out Macs. If you need to tap through your app instead of waiting on CI screenshots, `npx -y roomier up` in your project folder on Windows or Linux builds it on a rented Mac mini M6 and opens it in an iPhone simulator in your browser. It's US$139 a month, US$59 a week, or US$15 a day. A day or week ends on its own, and you can cancel a month any day and [only pay for the days you had it](https://roomier.dev/mac/order?for=month).

## Add this to an existing Capacitor app (Windows or Linux)

1. **Copy `.github/workflows/ios.yml` and `ci/`** from this repository into the root of yours, then stage the scripts as executable (works on Windows Git Bash, PowerShell, Linux, and macOS):

```sh
git add --chmod=+x ci/*.sh
```

2. **Check your Capacitor and build script setup.** Make sure your `package.json` uses Capacitor 9 (`@capacitor/core`, `@capacitor/ios`, `@capacitor/cli` at `9.2.1` or newer) and puts your web build under `"scripts": { "build": "..." }`. If your `ios/` folder is already committed, the workflow keeps it and runs `npx cap sync ios` (plus `pod install` if `ios/App/Podfile` exists). If `ios/` is not committed, the workflow runs `npx cap add ios` first.
3. **Check your bundle ID.** Confirm `appId` in `capacitor.config.json` or `capacitor.config.ts` matches your Bundle ID in Apple Developer.
4. **Push to `main`.** Open the **Actions** tab. In a few minutes, download `simulator-screenshot` (`build/simulator.png`) and `unsigned-ipa` (`build/App-unsigned.ipa`). No Apple account needed.

Starting from scratch instead? Click **Use this template**, create a public repository, push a commit to `main`, and download both artifacts from **Actions**. Replace the files in `www/` (or point `webDir` in `capacitor.config.json` at `dist`) and set your own `appId` before signing.

## Signing and TestFlight secrets (no Mac required)

Run these commands in Git Bash or WSL on Windows (or any Linux/macOS terminal). You need membership in the [Apple Developer Program](https://developer.apple.com/programs/) (US$99 a year). The `gh secret set` lines use the [GitHub CLI](https://cli.github.com/); if you don't use `gh`, paste each value in **Settings -> Secrets and variables -> Actions**.

Until the secrets exist, a manual run with signing enabled or a `v*` tag fails in a few seconds on Linux and lists every missing secret in plain English:

```text
Can't sign yet, because these secrets are missing: CERTIFICATE_P12, CERTIFICATE_PASSWORD, PROVISIONING_PROFILE
```

### 1. Distribution certificate (`CERTIFICATE_P12`, `CERTIFICATE_PASSWORD`)

Create a private key and Certificate Signing Request (`MSYS_NO_PATHCONV=1` keeps Git Bash on Windows from rewriting the `-subj` path):

```sh
MSYS_NO_PATHCONV=1 openssl req -new -newkey rsa:2048 -nodes \
  -keyout app.key -out app.csr \
  -subj "/emailAddress=you@example.com/CN=Your Name/C=US"
```

Upload `app.csr` at [Apple Certificates](https://developer.apple.com/account/resources/certificates/add), pick **Apple Distribution**, and download `distribution.cer`. Export a `.p12` and save both secrets:

```sh
openssl x509 -inform der -in distribution.cer -out distribution.pem
openssl pkcs12 -export -legacy -inkey app.key -in distribution.pem -out certificate.p12
base64 < certificate.p12 | gh secret set CERTIFICATE_P12
gh secret set CERTIFICATE_PASSWORD
```

Keep `-legacy` on OpenSSL 3 so macOS `security import` can open the `.p12` (drop `-legacy` if `openssl version` is 1.1). Never commit `app.key`; Apple does not keep a copy.

### 2. Provisioning profile (`PROVISIONING_PROFILE`)

Register your exact `appId` under [Identifiers](https://developer.apple.com/account/resources/identifiers/add/bundleId), create an **App Store Connect** profile under [Profiles](https://developer.apple.com/account/resources/profiles/add) using that Bundle ID and distribution certificate, download `profile.mobileprovision`, and save it:

```sh
base64 < profile.mobileprovision | gh secret set PROVISIONING_PROFILE
```

### 3. App Store Connect API key (`APP_STORE_KEY`, `APP_STORE_KEY_ID`, `APP_STORE_ISSUER_ID`)

Create the app record in [App Store Connect](https://appstoreconnect.apple.com/apps), then create a team key under **Users and Access ->** [Integrations -> App Store Connect API](https://appstoreconnect.apple.com/access/integrations/api) with the **App Manager** role. Download the `.p8` file (Apple lets you download it once) and save the three secrets (pass the raw `.p8` text starting with `-----BEGIN PRIVATE KEY-----`, not base64):

```sh
gh secret set APP_STORE_KEY < AuthKey_XXXXXXXXXX.p8
gh secret set APP_STORE_KEY_ID
gh secret set APP_STORE_ISSUER_ID
```

Open **Actions -> iOS -> Run workflow**, tick **Upload the signed .ipa to TestFlight**, and run it (or push a tag like `v1.0.0`).

## What this template doesn't handle

- **App extensions** (widgets, notification service extensions, share extensions, watch apps): Signing takes one `PROVISIONING_PROFILE` for the main `App` target. Each extension needs its own Bundle ID and provisioning profile.
- **Custom Xcode schemes and build configurations:** Assumes Capacitor's default `App` scheme and `Release` configuration (override the scheme with `CI_SCHEME`).
- **Gitignored files (Firebase `GoogleService-Info.plist`, `.env`):** Not present in CI unless committed or decoded from a GitHub secret before `ci/prepare.sh`.
- **CocoaPods-only plugins on Capacitor 9 Swift Package Manager:** Capacitor 9 uses SPM by default and silently skips plugins that lack `Package.swift`. `ci/prepare.sh` prints a warning when that happens; switch to an SPM-ready plugin or commit a CocoaPods-based `ios/` project (`npx cap add ios --packagemanager CocoaPods`).
- **Existing TestFlight build numbers higher than `GITHUB_RUN_NUMBER`:** `ci/archive.sh` sets `CURRENT_PROJECT_VERSION` to `${CI_BUILD_NUMBER:-${GITHUB_RUN_NUMBER:-1}.${GITHUB_RUN_ATTEMPT:-1}}`. Set `CI_BUILD_NUMBER` if App Store Connect already has a higher build number for your version.
- **USB debugging on a physical iPhone:** Cloud CI and rented Macs cannot connect to a phone over USB on your desk. Test on a real iPhone through TestFlight.

## Mistakes that really happen

| What goes wrong | Why it happens and how to fix it | Maker's link |
| --- | --- | --- |
| `Error: spawn xcodebuild ENOENT` or `Xcode is not installed` | `npx cap build ios`, `npx cap run ios`, and `npx cap open ios` require Xcode on macOS. Run only `npx cap add ios` and `npx cap sync ios` on Windows or Linux, and compile in CI. | [Capacitor iOS docs](https://capacitorjs.com/docs/ios) |
| `[warn] ... does not have a Package.swift`, then `"Plugin" is not implemented on ios` at runtime | Capacitor 9 uses Swift Package Manager by default. A CocoaPods-only plugin is skipped with a warning during `cap sync`, so the build passes and fails only on the iPhone. Upgrade the plugin or initialize with `npx cap add ios --packagemanager CocoaPods` (note CocoaPods trunk went read-only in December 2026). | [Capacitor SPM docs](https://capacitorjs.com/docs/ios/spm), [CocoaPods blog](https://blog.cocoapods.org/) |
| `npm` engine error or Xcode build failure on Capacitor 9 | `@capacitor/cli` 9.2.1 requires Node.js 24+ and Capacitor 9 requires Xcode 27. Older workflows pin Node 20/22 or `macos-26` (which only ships Xcode 26.x). Use `node-version: 24` and `runs-on: xcode-27`. | [Capacitor 9 upgrade guide](https://capacitorjs.com/docs/updating/9-0), [GitHub `xcode-27` image](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) |
| `Capacitor does not support provisioning profiles, but provisioning profile ... has been manually specified` | Passing `PROVISIONING_PROFILE_SPECIFIER=...` on the `xcodebuild` command line applies it to Swift Package targets (`CapApp-SPM`, `Capacitor`). `ci/archive.sh` patches manual signing onto the `App` target only. | [Capacitor `cap build` reference](https://capacitorjs.com/docs/cli/commands/build) |
| Keychain locks mid-build (300-second default timeout) | A fresh macOS keychain locks after 300 seconds, before long Xcode builds reach `codesign`. `ci/sign-in.sh` sets a six-hour timeout (`-t 21600`) and runs `set-key-partition-list`. | [GitHub Actions Xcode signing guide](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications) |
| `security import` rejects a valid `.p12` password | OpenSSL 3+ defaults to cipher algorithms that macOS rejects with a misleading password error. Export the `.p12` with `openssl pkcs12 -export -legacy`. | [OpenSSL `pkcs12` manual](https://docs.openssl.org/3.0/man1/openssl-pkcs12/) |
| `ITMS-90725` or App Store upload rejected for old SDK | Starting April 2027, App Store Connect requires apps built with Xcode 27 and the iOS 27 SDK. Use `xcode-27` instead of `macos-26`. | [Apple App Store submitting requirements](https://developer.apple.com/app-store/submitting/) |
| Workflow stays queued forever on `macos-13` or `macos-14` | GitHub retired `macos-13` (December 4, 2025) and `macos-14` (November 2, 2026), and `macos-15` begins deprecation on August 2, 2027. Switch to `xcode-27` (or `macos-26` for Xcode 26). | [GitHub `macos-14` retirement](https://github.com/actions/runner-images/issues/13518), [`macos-15` deprecation](https://github.com/actions/runner-images/issues/15456) |

## Runner, pricing, and pinned versions (checked December 29, 2026)

| Component | Pinned in this template | Source checked |
| --- | --- | --- |
| GitHub macOS runner | `xcode-27` (macOS 27.0.1, Xcode 27.0 to 27.2 + 27.3 RC, Node 24.24.0) | [GitHub `xcode-27` runner image](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) |
| GitHub pre-check runner | `ubuntu-slim` | [GitHub runner-images](https://github.com/actions/runner-images) |
| Capacitor | `@capacitor/core`, `@capacitor/ios`, `@capacitor/cli` `9.2.1` | [Capacitor 9 upgrade guide](https://capacitorjs.com/docs/updating/9-0) |
| Node.js | `24` (`@capacitor/cli` 9.2.1 requires `>=24.0.0`) | [Capacitor 9 upgrade guide](https://capacitorjs.com/docs/updating/9-0) |
| GitHub Actions | `actions/checkout@v7`, `actions/setup-node@v7`, `actions/upload-artifact@v7` | GitHub releases |

GitHub Actions standard macOS runners are free for public repositories. On private repositories, GitHub's free plan includes [US$12 a month](https://docs.github.com/en/billing/concepts/product-billing/github-actions), and a 3-core macOS runner costs [US$0.062 a minute](https://docs.github.com/en/billing/reference/actions-runner-pricing) (about 193 minutes included).

## Other ways, and when you need a real Mac

Start with free CI if you only need builds and TestFlight uploads: [Codemagic](https://codemagic.io/pricing/) gives personal accounts 250 free macOS minutes a month (US$0.095 a minute after that) with a [Capacitor YAML quick start](https://docs.codemagic.io/yaml-quick-start/building-an-ionic-app/), [Capawesome Cloud](https://capawesome.io/cloud/) offers managed Capacitor builds after [Ionic Appflow stopped taking new customers](https://ionic.io/blog/important-announcement-the-future-of-ionics-commercial-products), and Apple's [Xcode Cloud](https://developer.apple.com/xcode-cloud/) includes 25 compute hours a month with an Apple Developer membership and handles signing automatically once `ios/` is set up.

When you have to tap through the app in the iPhone simulator, inspect WKWebView in Safari, and change code again and again, waiting on CI runs gets slow, and a rented Mac is faster. We're [Roomier](https://roomier.dev/mac/capacitor-ios-without-a-mac), and we rent out whole Mac mini M6 machines in Calgary (12 cores, 16 GB of memory, 245 GB of disk with 130 GB free, macOS 27, with Xcode 27.3 and the iPhone simulator already installed): run `npx -y roomier up` in your Capacitor project folder on Windows or Linux to copy it over, install what's missing, build it, and open it in the iPhone simulator in your browser, for US$139 a month, US$59 a week, or US$15 a day (cancel a month anytime and [only pay for the days you had it](https://roomier.dev/mac/order?for=month)). [AWS EC2 Mac](https://aws.amazon.com/ec2/instance-types/mac/) and [MacStadium](https://www.macstadium.com/) are other options if you want a dedicated host inside a larger cloud setup.

## What was checked, and what wasn't

Checked on December 29, 2026:

- `ci/selftest.sh` passed locally on macOS (missing secret messages, wrapped multiline base64 decoding, immediate deletion of decoded temp files, `GITHUB_JOB` isolation, expired/mismatched/Xcode-managed profile checks, six-hour keychain signing and cleanup, Xcode 27 selection skipping Release Candidates, `capacitor.config.json` bundle ID detection, `ci/archive.sh` target-only `project.pbxproj` patcher and `CI_BUILD_NUMBER` override verified with `plutil -lint`, and `ci/upload.sh` CRLF stripping, ID trimming, and base64 `.p8` rejection).
- Package versions (`@capacitor/core`, `@capacitor/ios`, `@capacitor/cli` `9.2.1`), runner labels (`xcode-27`, `ubuntu-slim`), GitHub Actions versions (`v7`), and documentation URLs were checked against their live sources today.
- **Not yet checked on GitHub:** live `xcode-27` workflow completion (simulator screenshot, unsigned `.ipa`), real Apple Developer signing, and TestFlight upload.

```sh
ci/selftest.sh    # checks the scripts offline with generated test certificates, no Xcode needed
```

---

Made by [Roomier](https://roomier.dev/mac/capacitor-ios-without-a-mac), Meridian 15 Ltd., Calgary, Canada. Questions or fixes: hello@roomier.dev.

[MIT License](LICENSE). Not affiliated with Apple, GitHub, or Ionic. Xcode, TestFlight, and iPhone are trademarks of Apple Inc. GitHub is a trademark of GitHub, Inc. Capacitor is a trademark of Ionic / OutSystems.
