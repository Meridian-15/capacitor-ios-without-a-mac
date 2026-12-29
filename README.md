# How do I build a Capacitor iOS app without a Mac?

You write your web app on Windows or Linux, let Capacitor generate the native iOS project, and run Xcode on GitHub Actions' free macOS runners (for public repositories). Click **Use this template** to build a Capacitor 9 app for the iPhone simulator, save a screenshot artifact, and produce an unsigned device `.ipa` with no Apple account, then add your signing secrets when you are ready for TestFlight.

- **Works out of the box with no Apple account.** Every push builds the app on `xcode-27`, starts it in an iPhone simulator, saves `simulator.png` as an artifact, and packages `App-unsigned.ipa`.
- **Built for Capacitor 9 and Swift Package Manager.** Uses Node.js 24, Xcode 27, and target-only manual signing so Swift Package targets (`CapApp-SPM`, `Capacitor`) never fail with provisioning profile errors. Also detects legacy CocoaPods (`Podfile` + `App.xcworkspace`) automatically.
- **Tells you what is missing in seconds.** A Linux pre-check names every missing secret in plain English before requesting a Mac.
- **Avoids `errSecInternalComponent`.** Signs with an isolated six-hour keychain per run, verifies certificate-to-profile matches before archiving, and cleans up afterward.

No Fastlane, no Ruby setup for SPM projects, no third-party build action. Ten short scripts in `ci/`, MIT licensed.

## Start from this template

1. Click **Use this template** at the top of this page and create a public repository (GitHub Actions macOS runners are free on public repositories).
2. Push any commit to `main`. The **iOS** workflow starts automatically and uploads two artifacts: `simulator-screenshot` (`build/simulator.png`) and `unsigned-ipa` (`build/App-unsigned.ipa`).
3. Edit `capacitor.config.json` (`appId`, `appName`) and replace the files in `www/` with your web app (or point `webDir` at `dist` if you use Vite, React, Vue, or Svelte).
4. When you want a signed `.ipa` or a TestFlight upload, enroll in Apple's [Developer Program](https://developer.apple.com/programs/) (US$99 a year), add the secrets below, and run **Actions > iOS > Run workflow** (or push a tag like `v1.0.0`).

## Copy-paste into an existing Capacitor app

Already have a Capacitor app on Windows or Linux? You do not need to start over:

1. Copy the `ci/` folder and `.github/workflows/ios.yml` into the root of your repository.
2. Make the scripts executable so GitHub's Mac can run them:

```sh
git update-index --chmod=+x ci/*.sh
```

3. Make sure your `package.json` uses Capacitor 9 (`@capacitor/core`, `@capacitor/ios`, `@capacitor/cli` at `9.2.1` or newer) and has your web build under `"scripts": { "build": "..." }`. If your `ios/` folder is already committed, the workflow keeps it and runs `npx cap sync ios` (plus `pod install` if `ios/App/Podfile` exists). If `ios/` is not committed, the workflow runs `npx cap add ios` first.
4. Confirm `appId` in `capacitor.config.json` or `capacitor.config.ts` matches your bundle ID in Apple Developer.
5. Commit and push to `main`. You get the simulator screenshot and unsigned `.ipa` right away.

## The secrets for signing and TestFlight

If you run the workflow with signing enabled before adding secrets, the `secrets` job stops in a few seconds on Linux and prints the exact ones that are missing:

```text
Can't sign yet, because these secrets are missing: CERTIFICATE_P12, CERTIFICATE_PASSWORD, PROVISIONING_PROFILE
```

You can create every secret on Windows or Linux in a browser plus OpenSSL:

**1. Apple Distribution certificate (`.p12`).** Generate a key and certificate signing request on Windows (Git Bash / WSL) or Linux:

```sh
openssl req -new -newkey rsa:2048 -nodes -keyout app.key -out app.csr -subj "/emailAddress=you@example.com/CN=Your Name/C=US"
```

Upload `app.csr` under [Apple Certificates](https://developer.apple.com/account/resources/certificates/add), pick **Apple Distribution**, and download `distribution.cer`. Export it as a `.p12` and save the secrets:

```sh
openssl x509 -inform der -in distribution.cer -out distribution.pem
openssl pkcs12 -export -legacy -inkey app.key -in distribution.pem -out certificate.p12
base64 < certificate.p12 | gh secret set CERTIFICATE_P12
gh secret set CERTIFICATE_PASSWORD
```

Keep `app.key` out of git and store it safely. On OpenSSL 3+, `-legacy` is required so macOS `security import` can open the `.p12`.

**2. App Store Connect provisioning profile.** Register your `appId` under [Identifiers](https://developer.apple.com/account/resources/identifiers/add/bundleId), create an **App Store Connect** profile under [Profiles](https://developer.apple.com/account/resources/profiles/add) linked to that ID and certificate, download it, and save it:

```sh
base64 < profile.mobileprovision | gh secret set PROVISIONING_PROFILE
```

**3. TestFlight upload key (optional, for `upload: true` or `v*` tags).** Create the app record in [App Store Connect](https://appstoreconnect.apple.com/apps) and create a team API key under [Integrations](https://appstoreconnect.apple.com/access/integrations/api) with the **App Manager** role:

```sh
gh secret set APP_STORE_KEY < AuthKey_XXXXXXXXXX.p8
gh secret set APP_STORE_KEY_ID
gh secret set APP_STORE_ISSUER_ID
```

## Runner and versions (checked December 29, 2026)

| Component | Pinned in this template | Source checked |
| --- | --- | --- |
| GitHub macOS runner | `xcode-27` (macOS 27.0.1, Xcode 27.0 to 27.2 + 27.3 RC, Node 24.24.0) | [GitHub `xcode-27` runner image](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) |
| GitHub pre-check runner | `ubuntu-slim` | [GitHub runner-images](https://github.com/actions/runner-images) |
| Capacitor | `@capacitor/core`, `@capacitor/ios`, `@capacitor/cli` `9.2.1` | [Capacitor 9 upgrade guide](https://capacitorjs.com/docs/updating/9-0) |
| Node.js | `24` (`@capacitor/cli` 9.2.1 requires `>=24.0.0`) | [Capacitor 9 upgrade guide](https://capacitorjs.com/docs/updating/9-0) |
| GitHub Actions | `actions/checkout@v7`, `actions/setup-node@v7`, `actions/upload-artifact@v7` | GitHub releases |

GitHub Actions macOS runners are free for public repositories. On private repositories, GitHub's free plan includes [US$12 a month](https://docs.github.com/en/billing/concepts/product-billing/github-actions), and a 3-core macOS runner costs [US$0.062 a minute](https://docs.github.com/en/billing/reference/actions-runner-pricing) (about 193 minutes included).

## Mistakes that really happen

| What goes wrong | Why it happens and how to fix it | Maker's link |
| --- | --- | --- |
| `Error: spawn xcodebuild ENOENT` or `Xcode is not installed` | `npx cap build ios`, `npx cap run ios`, and `npx cap open ios` require Xcode on macOS. Run only `npx cap add ios` and `npx cap sync ios` on Windows or Linux, and compile in CI. | [Capacitor iOS docs](https://capacitorjs.com/docs/ios) |
| `[warn] ... does not have a Package.swift`, then `"Plugin" is not implemented on ios` at runtime | Capacitor 9 uses Swift Package Manager by default. A CocoaPods-only plugin is skipped with a warning during `cap sync`, so the build still passes and fails only on the iPhone. Upgrade the plugin or initialize with `npx cap add ios --packagemanager CocoaPods` (note CocoaPods trunk went read-only in December 2026). | [Capacitor SPM docs](https://capacitorjs.com/docs/ios/spm), [CocoaPods blog](https://blog.cocoapods.org/) |
| `npm` engine error or Xcode build failure on Capacitor 9 | `@capacitor/cli` 9.2.1 requires Node.js 24+ and Capacitor 9 requires Xcode 27. Older tutorials pin Node 20/22 or `macos-26` (which only ships Xcode 26.x). Use `node-version: 24` and `runs-on: xcode-27`. | [Capacitor 9 upgrade guide](https://capacitorjs.com/docs/updating/9-0), [GitHub `xcode-27` image](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) |
| `Capacitor does not support provisioning profiles, but provisioning profile ... has been manually specified` | Passing `PROVISIONING_PROFILE_SPECIFIER=...` on the `xcodebuild` command line applies it to Swift Package targets (`CapApp-SPM`, `Capacitor`). `ci/archive.sh` patches manual signing onto the `App` target only. | [Capacitor `cap build` reference](https://capacitorjs.com/docs/cli/commands/build) |
| `errSecInternalComponent` when signing fails after 5 minutes | A new macOS keychain locks itself after 300 seconds, right before Xcode reaches `codesign`. `ci/sign-in.sh` sets a six-hour timeout (`-t 21600`) and configures `set-key-partition-list`. | [GitHub Actions Xcode signing guide](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications) |
| `security import` rejects a valid `.p12` password | OpenSSL 3+ defaults to cipher algorithms that older macOS Security frameworks reject with a misleading password error. Export the `.p12` with `openssl pkcs12 -export -legacy`. | [OpenSSL `pkcs12` manual](https://docs.openssl.org/3.0/man1/openssl-pkcs12/) |
| `ITMS-90725` or App Store upload rejected for old SDK | Starting April 2027, App Store Connect requires apps built with Xcode 27 and the iOS 27 SDK. Use `xcode-27` instead of `macos-26`. | [Apple App Store submitting requirements](https://developer.apple.com/app-store/submitting/) |
| Workflow stays queued forever on `macos-13` or `macos-14` | GitHub retired `macos-13` (December 4, 2025) and `macos-14` (November 2, 2026), and `macos-15` begins deprecation on August 2, 2027. Switch to `xcode-27` (or `macos-26` for Xcode 26). | [GitHub `macos-14` retirement](https://github.com/actions/runner-images/issues/13518), [`macos-15` deprecation](https://github.com/actions/runner-images/issues/15456) |

## Other ways, and when you need a real Mac

If you would rather skip shell scripts for CI signing, [Codemagic](https://codemagic.io/pricing/) gives personal accounts 250 free macOS minutes a month (US$0.095 a minute after that) with a [Capacitor YAML quick start](https://docs.codemagic.io/yaml-quick-start/building-an-ionic-app/), [Capawesome Cloud](https://capawesome.io/cloud/) offers managed Capacitor builds after [Ionic Appflow stopped taking new customers](https://ionic.io/blog/important-announcement-the-future-of-ionics-commercial-products), and Apple's [Xcode Cloud](https://developer.apple.com/xcode-cloud/) includes 25 compute hours a month with an Apple Developer membership and handles signing automatically. When you have to tap through the app in the iPhone simulator, inspect WKWebView in Safari, and change code again and again, waiting on CI runs gets slow, and a rented Mac is faster: [Roomier](https://roomier.dev/mac/capacitor-ios-without-a-mac) rents a whole Mac mini M6 with Xcode 27.3 and the iPhone simulator preinstalled (US$15 a day, US$59 a week, US$139 a month, cancel anytime, you only pay for the days you had it) and `npx -y roomier up` copies a Capacitor project over, builds it, and opens it in the iPhone simulator; [AWS EC2 Mac](https://aws.amazon.com/ec2/instance-types/mac/) and [MacStadium](https://www.macstadium.com/) are other options if you want a dedicated host inside a larger cloud setup.

## What was checked, and what wasn't

Checked on December 29, 2026:

- `ci/selftest.sh` passed locally on macOS (missing secret messages, expired/mismatched/Xcode-managed profile checks, isolated six-hour keychain signing and cleanup, Xcode 27 selection skipping Release Candidates, `capacitor.config.json` bundle ID detection, and `ci/archive.sh`'s target-only `project.pbxproj` patcher verified with `plutil -lint`).
- All package versions (`@capacitor/core`, `@capacitor/ios`, `@capacitor/cli` `9.2.1`), runner labels (`xcode-27`, `ubuntu-slim`), GitHub Actions versions (`v7`), and documentation URLs were checked against their live sources today.
- **Not yet run on GitHub:** the live `xcode-27` workflow run (simulator screenshot, unsigned `.ipa`, real App Store profile signing, and TestFlight upload). Those are verified on the first push to GitHub.

```sh
ci/selftest.sh    # checks the scripts offline with generated test certificates, no Xcode needed
```

---

Made by [Roomier](https://roomier.dev/mac/capacitor-ios-without-a-mac), Meridian 15 Ltd., Calgary, Canada. Questions or fixes: hello@roomier.dev.

[MIT License](LICENSE). Not affiliated with Apple, GitHub, or Ionic. Xcode, TestFlight, and iPhone are trademarks of Apple Inc. GitHub is a trademark of GitHub, Inc. Capacitor is a trademark of Ionic / OutSystems.
