# How do I build a Capacitor iOS app without a Mac?

Write your web app on Windows or Linux, let Capacitor generate the native iOS project, and run Xcode on GitHub Actions' free macOS runners (for public repositories). Every push builds a Capacitor app for the iPhone simulator, saves a screenshot artifact, and produces an unsigned device `.ipa` with no Apple account, and once you add signing secrets the same workflow archives with Xcode 27 and uploads to TestFlight.

<img src="docs/simulator.png" width="230" alt="This template's Capacitor app in the iPhone simulator, captured by GitHub Actions">

That's this repository's app on December 30, 2026, from [this run](https://github.com/Meridian-15/capacitor-ios-without-a-mac/actions/runs/52648441373): 11 minutes on GitHub's Mac, after 18 minutes of waiting for one. The run before it took 8.5 minutes, after 28 of waiting.

We're [Roomier](https://roomier.dev/mac/capacitor-ios-without-a-mac), and we rent out Macs. If you need to tap through your app instead of waiting on CI screenshots, `npx -y roomier up` in your project folder on Windows or Linux builds it on a 16 GB Mac mini M6 and opens it in an iPhone simulator in your browser, with no ID check. It's US$139 a month, US$59 a week, or [US$15 a day](https://roomier.dev/mac/order?for=day&from=github): a day or week ends on its own, and you can cancel a month any day and [only pay for the days you had it](https://roomier.dev/mac/order?for=month&from=github).

## Add this to an existing Capacitor app (Windows or Linux)

1. **Copy `.github/workflows/ios.yml` and `ci/`** from this repository into the root of yours, then stage the scripts as executable (works on Windows Git Bash, PowerShell, Linux, and macOS):

```sh
git add --chmod=+x ci/*.sh
```

2. **Check your Capacitor version, package manager, and build folder.**
   - **Capacitor 7, 8, and 9:** Works with Capacitor 7 (`7.6.11`, Node 20+, CocoaPods default), Capacitor 8 (`8.7.2`, Node 22+, Swift Package Manager default), and Capacitor 9 (`9.2.1`, Node 24+, SPM default). `xcode-27` builds all three, and App Store Connect requires Xcode 27 from April 2027. If an older Capacitor 7 or 8 plugin needs Xcode 26 before April 2027, change `runs-on: macos-26` and `ci/xcode.sh 26` (and set `node-version` to `20` or `22` if your web build needs it).
   - **Package managers and monorepos:** `ci/prepare.sh` detects `pnpm-lock.yaml`, `yarn.lock`, `bun.lock`/`bun.lockb`, and `package-lock.json` (at the app folder or monorepo root) and runs your `build` script. For a monorepo or custom build, uncomment `CI_APP_DIR` or `CI_BUILD_CMD` in `.github/workflows/ios.yml`. Point `webDir` in `capacitor.config.*` at your actual output folder (`dist`, `build`, `out`, `www`).
   - **Committed `ios/` vs generated in CI:** If `ios/` is committed, the workflow keeps it, runs `npx cap sync ios`, and installs CocoaPods if `ios/App/Podfile` exists. If `ios/` is not committed, it runs `npx cap add ios` first (set `CI_PACKAGE_MANAGER: CocoaPods` if you use CocoaPods-only plugins). Generating `ios/` in CI is fine for simulator screenshots, **but commit `ios/` before shipping to TestFlight** so your `Info.plist` permission strings (`NSCameraUsageDescription`, `NSLocationWhenInUseUsageDescription`, `ITSAppUsesNonExemptEncryption`), app icons (`Assets.xcassets/AppIcon.appiconset`, or generate them with `@capacitor/assets`), `MARKETING_VERSION`, and entitlements (`App.entitlements` for Push Notifications) stay intact.
3. **Check your bundle ID.** Confirm `appId` in `capacitor.config.json` or `capacitor.config.ts` (or `PRODUCT_BUNDLE_IDENTIFIER` in `project.pbxproj`) matches your Bundle ID in Apple Developer.
4. **Push to `main`.** Open the **Actions** tab. Once the runner finishes, download `simulator-screenshot` (`build/simulator.png`) and `unsigned-ipa` (`build/App-unsigned.ipa`). No Apple account needed.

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

Keep `-legacy` on OpenSSL 3 (including Git Bash on Windows) so macOS `security import` can open the `.p12` (drop `-legacy` on OpenSSL 1.1 or macOS's built-in LibreSSL). Never commit `app.key`; Apple does not keep a copy.

### 2. Provisioning profile (`PROVISIONING_PROFILE`)

Register your exact `appId` under [Identifiers](https://developer.apple.com/account/resources/identifiers/add/bundleId) (turn on capabilities like Push Notifications or Sign in with Apple there first if your app uses them). Create an **App Store Connect** profile under [Profiles](https://developer.apple.com/account/resources/profiles/add) using that Bundle ID and distribution certificate, download `profile.mobileprovision`, and save it:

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

- **App extensions** (widgets, push notification service extensions, share extensions, watch apps): Signing takes one `PROVISIONING_PROFILE` for the main `App` target. Each extension needs its own Bundle ID and provisioning profile.
- **Custom build configurations:** Assumes Xcode's `Release` configuration for archiving and `Debug` for the simulator (override the scheme with `CI_SCHEME`).
- **Gitignored native files (Firebase `GoogleService-Info.plist`, `.env`):** Not present in CI unless committed or decoded from a GitHub secret before `ci/prepare.sh`. (`ci/common.sh` checks for a missing referenced `GoogleService-Info.plist` or `.entitlements` file and fails fast with a plain message.)
- **Permissions, icons, and entitlements when `ios/` is not committed:** A generated `ios/` folder ships Capacitor's default icon, version `1.0`, no `Info.plist` usage descriptions, and no `App.entitlements`. Commit `ios/` (or generate icons with `@capacitor/assets` and set `CI_MARKETING_VERSION`) before shipping to TestFlight.
- **CocoaPods-only plugins on Capacitor 8/9 Swift Package Manager:** Capacitor 8 and 9 use SPM by default and skip plugins without `Package.swift`. `ci/prepare.sh` prints a warning when that happens; switch to an SPM-ready plugin, commit a CocoaPods `ios/` project, or set `CI_PACKAGE_MANAGER: CocoaPods`.
- **Existing TestFlight build numbers higher than `GITHUB_RUN_NUMBER`:** `ci/archive.sh` sets `CURRENT_PROJECT_VERSION` (and literal `CFBundleVersion` in `Info.plist` if hardcoded) to `${CI_BUILD_NUMBER:-${GITHUB_RUN_NUMBER:-1}.${GITHUB_RUN_ATTEMPT:-1}}`. Set `CI_BUILD_NUMBER` if App Store Connect already has a higher build number for your version.
- **USB debugging on a physical iPhone:** Cloud CI and rented Macs cannot connect to a phone over USB on your desk. Test on a real iPhone through TestFlight.

## Mistakes that really happen

| What goes wrong | Why it happens and how to fix it | Maker's link |
| --- | --- | --- |
| `Error: spawn xcodebuild ENOENT` or `Xcode is not installed` | `npx cap build ios`, `npx cap run ios`, and `npx cap open ios` require Xcode on macOS. Run only `npx cap add ios` and `npx cap sync ios` on Windows or Linux, and compile in CI. | [Capacitor iOS docs](https://capacitorjs.com/docs/ios) |
| `[warn] ... does not have a Package.swift`, then `"Plugin" is not implemented on ios` at runtime | Capacitor 8 and 9 use Swift Package Manager by default. A CocoaPods-only plugin is skipped with a warning during `cap sync`, so the build passes and fails only on the iPhone. Upgrade the plugin or initialize with `npx cap add ios --packagemanager CocoaPods` (note CocoaPods trunk went read-only in December 2026). | [Capacitor SPM docs](https://capacitorjs.com/docs/ios/spm), [CocoaPods blog](https://blog.cocoapods.org/) |
| `npm` engine error or Xcode build failure on Capacitor 9 | `@capacitor/cli` 9.2.1 requires Node.js 24+ and Capacitor 9 requires Xcode 27 (Capacitor 8 needs Node 22+, Capacitor 7 needs Node 20+). Use `node-version: 24` and `runs-on: xcode-27`. | [Capacitor 9 upgrade guide](https://capacitorjs.com/docs/updating/9-0), [GitHub `xcode-27` image](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) |
| `Capacitor does not support provisioning profiles, but provisioning profile ... has been manually specified` | Passing `PROVISIONING_PROFILE_SPECIFIER=...` on the `xcodebuild` command line applies it to Swift Package targets (`CapApp-SPM`, `Capacitor`). `ci/archive.sh` patches manual signing onto the `App` target only. | [Capacitor `cap build` reference](https://capacitorjs.com/docs/cli/commands/build) |
| Missing `aps-environment` entitlement or `ITMS-90683` missing permission string | Push notifications require Push Notifications enabled on the App ID before generating `PROVISIONING_PROFILE` (`ci/sign-in.sh` checks this upfront). Camera, photos, location, and microphone plugins need usage description keys in `ios/App/App/Info.plist`. | [Capacitor iOS docs](https://capacitorjs.com/docs/ios) |
| Keychain locks mid-build (300-second default timeout) | A fresh macOS keychain locks after 300 seconds, before long Xcode builds reach `codesign`. `ci/sign-in.sh` sets a six-hour timeout (`-t 21600`) and runs `set-key-partition-list`. | [GitHub Actions Xcode signing guide](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications) |
| `security import` rejects a valid `.p12` password | OpenSSL 3+ defaults to cipher algorithms that macOS rejects with a misleading password error. Export the `.p12` with `openssl pkcs12 -export -legacy`. | [OpenSSL `pkcs12` manual](https://docs.openssl.org/3.0/man1/openssl-pkcs12/) |
| App Store upload rejected for old SDK | Starting April 2027, App Store Connect requires apps built with Xcode 27 and the iOS 27 SDK. Use `xcode-27` instead of `macos-26`. | [Apple App Store submitting requirements](https://developer.apple.com/app-store/submitting/) |
| Workflow stays queued forever on retired macOS labels | GitHub retired `macos-13` and `macos-14` (November 2, 2026), and `macos-15` begins deprecation on August 2, 2027. Switch to `xcode-27` (or `macos-26` for Xcode 26). Note that `xcode-27` can queue during peak demand on GitHub Actions. | [GitHub `macos-14` retirement](https://github.com/actions/runner-images/issues/13518), [`macos-15` deprecation](https://github.com/actions/runner-images/issues/15456) |

## Runner, pricing, and pinned versions (checked December 29, 2026)

| Component | Pinned in this template | Source checked |
| --- | --- | --- |
| GitHub macOS runner | `xcode-27` (macOS 27.0.1, Xcode 27.0 to 27.2 + 27.3 RC, Node 24.24.0, CocoaPods 1.17.0) | [GitHub `xcode-27` runner image](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) |
| GitHub pre-check runner | `ubuntu-slim` | [GitHub runner-images](https://github.com/actions/runner-images) |
| Capacitor | `@capacitor/core`, `@capacitor/ios`, `@capacitor/cli` `9.2.1` (`7.6.11` and `8.7.2` also work) | [Capacitor 9 upgrade guide](https://capacitorjs.com/docs/updating/9-0) |
| Node.js | `24` (`@capacitor/cli` 9.2.1 requires `>=24.0.0`) | [Capacitor 9 upgrade guide](https://capacitorjs.com/docs/updating/9-0) |
| GitHub Actions | `actions/checkout@v7` (`v7.0.1`), `actions/setup-node@v7` (`v7.2.0`), `actions/upload-artifact@v7` (`v7.0.2`) | GitHub releases |

GitHub Actions standard macOS runners are free for public repositories. On private repositories, GitHub's free plan includes [US$12 a month](https://docs.github.com/en/billing/concepts/product-billing/github-actions), and a 3-core macOS runner costs [US$0.062 a minute](https://docs.github.com/en/billing/reference/actions-runner-pricing) (about 193 minutes included). Once your repo has a lockfile, you can add `cache: npm` (or `yarn`/`pnpm`) under `actions/setup-node@v7` to speed up installs.

## Other ways, and when you need a real Mac

Start with free CI or a managed Capacitor builder if you only need builds and TestFlight uploads (prices checked December 29, 2026):

- **[Codemagic](https://codemagic.io/pricing/):** 250 free macOS M2 minutes a month for individuals (1 team member); pay-as-you-go is US$0.095 a minute (M2) or US$0.114 a minute (M4), with a [Capacitor/Ionic YAML quick start](https://docs.codemagic.io/yaml-quick-start/building-an-ionic-app/).
- **[Capawesome Cloud](https://capawesome.io/cloud/):** Ionic's recommended migration partner off Appflow. 14-day free trial; [Standard plan](https://capawesome.io/pricing/) is US$19 a month (200 build minutes on macOS M4, US$0.08 per extra minute with a hard spend limit, plus Live Updates and App Store publishing).
- **[Capgo Build](https://capgo.app/native-build/):** Managed iOS and Android Capacitor builds on M4 Macs with guided signing setup. 14-day free trial (no card), [pay-as-you-go](https://capgo.app/pricing/) from US$5 in prepaid credits (from US$0.08 a minute on the first 100 minutes; iOS counts 2x Android minutes), or Solo at US$14 a month (US$12 a month billed yearly) with 1 build hour a month (30 minutes iOS).
- **[Apple Xcode Cloud](https://developer.apple.com/xcode-cloud/):** 25 compute hours a month included with an Apple Developer Program membership (US$99 a year), though setting up your first workflow still requires opening the project in Xcode once.
- **Ionic Appflow:** [Discontinued new customer sales](https://ionic.io/blog/important-announcement-the-future-of-ionics-commercial-products) on February 11, 2025; existing Appflow customers keep access through December 31, 2027.

When you have to tap through the app in the iPhone simulator, inspect WKWebView in Safari, and change code again and again, waiting on CI runs gets slow, and a rented Mac is faster. We're [Roomier](https://roomier.dev/mac/capacitor-ios-without-a-mac), and we rent out whole Mac mini M6 machines in Calgary (12 cores, 16 GB of memory, 245 GB of disk with 130 GB free, macOS 27, with Xcode 27.3 and the iPhone simulator already installed, standard user by default or administrator rights if you say so when you order, same price, with less memory): run `npx -y roomier up` in your Capacitor project folder on Windows or Linux to copy it over, install what's missing, build it, and open it in the iPhone simulator in your browser, with no ID check, for US$139 a month, US$59 a week, or [US$15 a day](https://roomier.dev/mac/order?for=day&from=github) (a day or week ends on its own, and you can cancel a month anytime and [only pay for the days you had it](https://roomier.dev/mac/order?for=month&from=github)). [AWS EC2 Mac](https://aws.amazon.com/ec2/instance-types/mac/) and [MacStadium](https://www.macstadium.com/) are other options if you want a dedicated host inside a larger cloud setup.

**This workflow on a Mac of your own:** it took 11 min 15 s on GitHub's standard Mac and 59 seconds on our Mac mini M6. After one changed line, it took 51 seconds there. One run each, without the wait for a Mac. [What was the same, and what wasn't](https://github.com/Meridian-15/ios-build-times/blob/main/whole-workflows/README.md). In a private repository, `npx -y roomier runner` connects a [rented M6](https://roomier.dev/mac/order?for=month&from=github), and `runs-on: roomier` sends the job there. In a public one, stay with GitHub's Macs: they're free.

## What was checked, and what wasn't

Checked on December 29, 2026:

- `ci/selftest.sh` passed locally on macOS (missing secret messages, wrapped multiline base64 decoding, immediate deletion of decoded temp files, `GITHUB_JOB` isolation, expired/mismatched/Xcode-managed/missing-push-entitlement profile checks, six-hour keychain signing and cleanup, Xcode 27 selection skipping Release Candidates, `bundle_id` across `capacitor.config.json`, commented `capacitor.config.ts`, and `project.pbxproj` with extension targets, `check_ios_project` for missing `GoogleService-Info.plist` and `.entitlements`, `ci/prepare.sh` monorepo + pnpm + custom `webDir` + CocoaPods, `ci/simulator.sh` and `ci/unsigned.sh` with spaced `My App.app` skipping `AppTests.app`, `ci/archive.sh` target-only `project.pbxproj` patcher with hyphenated bundle ID, literal `Info.plist` version patching and restore, and `ci/upload.sh` CRLF stripping, ID trimming, and base64 `.p8` rejection).
- Package versions (`@capacitor/core`, `@capacitor/ios`, `@capacitor/cli` `9.2.1`, `8.7.2`, `7.6.11`), runner labels (`xcode-27`, `ubuntu-slim`), GitHub Actions versions (`v7`), competitor pricing, and documentation URLs were checked against their live sources today.
- **Checked on GitHub on December 30, 2026:** [a full run on `xcode-27`](https://github.com/Meridian-15/capacitor-ios-without-a-mac/actions/runs/52648441373), with the simulator screenshot above and the unsigned `.ipa`.
- **Not checked:** signing with a real Apple Developer account and the upload to TestFlight.

```sh
ci/selftest.sh    # checks the scripts offline with generated test certificates, no Xcode needed
```

---

Made by [Roomier](https://roomier.dev/mac/capacitor-ios-without-a-mac), Meridian 15 Ltd., Calgary, Canada. Questions or fixes: hello@roomier.dev.

[MIT License](LICENSE). Not affiliated with Apple, GitHub, or Ionic. Xcode, TestFlight, and iPhone are trademarks of Apple Inc. GitHub is a trademark of GitHub, Inc. Capacitor is a trademark of Ionic / OutSystems.
