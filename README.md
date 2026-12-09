# Decide For Me

Type "Should I ...", click Decide, get YES or NO. Then do it.

## Install (macOS 13 or later)

1. Unzip, or clone this repository.
2. Open Terminal, type `bash ` (with a space), drag `install.sh` into the window, press Return.
3. If asked to install Apple's command line tools, do so, then repeat step 2.

## How the answer is chosen

The app reads the latest value from the CU Randomness Beacon (random.colorado.edu),
mixes it with fresh randomness from your Mac and your question, and takes one bit.
The mix is needed because the beacon publishes in rounds: on its own, every click
within a round would give the same answer. If the beacon cannot be reached, the
app says so and uses your Mac's randomness alone.

The first answer to a question stands for one hour. No re-rolling.

Use it for small, reversible choices, not for money, health or safety.

## Android app (in `android/`)

Yes/no answer, 5-second countdown, check-in with streak, shareable image, and a banner ad on the
history screen only.

Every push builds a test APK: open the Actions tab, pick the latest "android" run and download
`decide-for-me-test-apk`.

It uses Google's **test** ads. Before publishing:

1. Create an AdMob account, then set `ADMOB_APP_ID` and `ADMOB_BANNER_ID` for the release build.
2. Set up a consent message in AdMob (Privacy & messaging).
3. Create a signing key and build a release bundle (`.aab`). Never commit the key.
4. Fill in `PRIVACY.md` and host it at a public link.
5. Run the 12-tester, 14-day closed test, then apply for production.

## iPhone app (in `ios/`)

Same features as Android. The Xcode project is generated from `project.yml` with
[XcodeGen](https://github.com/yonaskolb/XcodeGen), so it is never committed.

On your Mac: `brew install xcodegen && xcodegen generate && open DecideForMe.xcodeproj`, then press Run.
Every push also builds it on a simulated iPhone and saves screenshots to the `screenshots-ios` branch.

It uses Google's **test** ads. To publish on the App Store:

1. Join the Apple Developer Program (US$99 a year) and accept its agreements.
2. Create an AdMob iOS app, then set `ADMOB_APP_ID` and `ADMOB_BANNER_ID` in `project.yml`.
3. In Xcode, select your team under Signing, then Product > Archive > Distribute App.
4. In App Store Connect: add screenshots, the privacy policy link and the privacy answers
   (data linked to you: none; data used to track you: none unless you add personalised ads).
