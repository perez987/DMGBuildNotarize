# CLAUDE.md

Guidance for agents working in this repository.

## What it is

DMGBuildNotarize is a macOS SwiftUI app (macOS 14.6+, Swift 5 with default MainActor isolation; one SPM dependency: Sparkle, for app updates). It turns a Developer ID–signed `.app` into a signed, notarized and stapled DMG: validate app → validate notary profile → build DMG → sign → notarize → staple → verify (`PackagingStage`, run by `PackagingPipeline`).

The DMG is built with a built-in Swift port of `appdmg` (LinusU/node-appdmg), the same code as in the sibling project NotarizeDMG. Needs no Node/npm.

There is **no Finder/AppleScript path and no create-dmg path** any more. Both were removed on purpose: the Finder often fails to persist the DMG window layout on macOS Tahoe, AppleScript needs Automation permission, and create-dmg needs Node/npm installed by the user. Do not reintroduce AppleScript, Finder automation, `NSAppleEventsUsageDescription`, the `com.apple.security.automation.apple-events` entitlement, or external DMG tools.

## Layout

```
README.md                          User docs (English)
Images/                            README screenshots
Releases-changelog.md              Release history (publish.sh adds an entry per release)
appcast.xml                        Sparkle feed read by SUFeedURL (rewritten by Scripts/publish.sh)
Scripts/                           release.sh, publish.sh, make-dmg.swift, update-feed.py (see Releasing)
Distribute/                        DMGs built by release.sh (git-ignored)
Xcode-project/
  DMGBuildNotarize.xcodeproj       Scheme DMGBuildNotarize; targets DMGBuildNotarize and DMGBuildNotarizeTests
                                   (file-system synchronized groups: new files are picked up automatically)
  DMGBuildNotarize/
    App/                           @main, incl. the "Check for Updates…" menu command
    Info.plist                     Sparkle keys only (SUFeedURL, SUPublicEDKey, …); merged with the generated Info.plist,
                                   excluded from the synchronized group's resources
    Model/                         AppBundleInfo, PackagingJob, PackagingStage, SigningIdentity, AppLanguage
    Services/
      PackagingPipeline.swift      The whole workflow, one stage after another
      DmgBuilder.swift             Work folder context, buildDMG (calls AppdmgBuilder), verify, publish, clean
      Appdmg/
        AppdmgBuilder.swift        Fills in the appdmg.json template per job, parses it into a Spec
        AppdmgPipeline.swift       Swift port of appdmg's lib/appdmg.js (hdiutil, ditto, tiffutil, bless)
        DSStoreWriter.swift        Swift port of ds-store + macos-alias (.DS_Store and background alias)
        DMGWindowDesign.swift      Arrow layout (read from appdmg.json) and the transparent arrow PNGs
        appdmg.json                The DMG window spec (bundled resource, same for every DMG)
      UpdaterController.swift      Wraps Sparkle's SPUStandardUpdaterController
      ProcessRunner, SigningClient, NotaryClient, AppValidator, CredentialSetupService
    Stores/                        AppSettings (UserDefaults + Keychain), PackagingController (main window state)
    Views/                         ContentView, SettingsView (incl. the DMG Window card), CredentialSetupSheet, …
    <lang>.lproj/Localizable.strings  en, es, de, fr, it
  DMGBuildNotarizeTests/           XCTest (hosted in the app)
```

## How the DMG is built

The Swift port follows appdmg 0.6.6 and its `ds-store` 0.1.6 and `macos-alias` 0.2.12 dependencies (all MIT). Keep `Services/Appdmg/` in sync with NotarizeDMG (`Xcode-project/NotarizeDMG/Model/` there); the only intended differences are `AppdmgBuilder.prepare`'s signature and a few `nonisolated` markers needed by default MainActor isolation.

- `appdmg.json` is the same file as NotarizeDMG's (only the placeholder text differs), so both apps make identical DMG windows: 600 × 320 window, 128-pt icons at (150, 105) and (450, 105), ULFO, APFS, no background picture — only a grey arrow on a transparent image. `DMGWindowDesign.defaultLayout` must match the JSON.
- `DmgBuilder.buildDMG` calls `AppdmgBuilder.prepare(appURL:title:dmgURL:workDirectory:)` with the volume name from the main window (cut to 27 characters) and `context.compressedImageURL` in the job's temp work folder, then `AppdmgBuilder.build`, which logs appdmg's 13 steps. Tool output is only shown when a tool fails.
- The DMG is not code-signed in the build; the next stage signs it. It is moved to the chosen output path only after verification (`publishOutput`), replacing an existing file only if the user confirmed.

## Build and test

```bash
cd Xcode-project
xcodebuild -project DMGBuildNotarize.xcodeproj -scheme DMGBuildNotarize -configuration Debug -derivedDataPath <scratch dir> build
xcodebuild test -project DMGBuildNotarize.xcodeproj -scheme DMGBuildNotarize -derivedDataPath <scratch dir>
```

`testBuildDmgCreatesStyledImage` builds a real DMG from a fixture app with `hdiutil` (no notarization).

## Sparkle updates

- `UpdaterController` (Services) wraps `SPUStandardUpdaterController` (Sparkle SPM package, minimum 2.9.4; `Package.resolved` pins 2.10.1) and publishes `canCheckForUpdates`; `DMGBuildNotarizeApp` adds "Check for Updates…" after "About" in the app menu.
- `SUFeedURL` is `appcast.xml` on `main` of perez987/DMGBuildNotarize (raw.githubusercontent.com). `SUPublicEDKey` is the same EdDSA key as About This Hack and the user's other apps (private key in the login keychain, account `ed25519`). The app is not sandboxed, so no Sparkle XPC entitlements are needed.
- `CURRENT_PROJECT_VERSION` is the build number Sparkle compares (`0160` for 1.6.0); raise it with every release.

## Releasing

Same workflow as About This Hack (`Scripts/` there), adapted to this repository:

1. Raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` (e.g. 1.6.1 / 0161) in the project; commit and push.
2. `./Scripts/release.sh` stops if release `<version>` already exists on GitHub, if `appcast.xml` announces a higher build, or if there are uncommitted changes (`ALLOW_DIRTY=1` builds a test DMG that can't be published; `DMG_ONLY=1` reuses the notarized app in the cache). It archives, exports with Developer ID, notarizes and staples the app, then builds `Distribute/DMGBuildNotarize-<version>.dmg` with the app's own appdmg port: it compiles `Scripts/make-dmg.swift` together with `Services/Appdmg/*.swift` (`swiftc -parse-as-library -default-isolation MainActor`) and uses `Services/Appdmg/appdmg.json`, so the release DMG looks exactly like the DMGs the app makes, without Node/npm. Then it signs, notarizes and staples the DMG and writes `<dmg>.commit`. Work folder: `~/Library/Caches/DMGBuildNotarizeRelease` (its DerivedData holds Sparkle's `sign_update`).
3. `RELEASE_TITLE='Summary' RELEASE_NOTES=$'First change\nSecond change' ./Scripts/publish.sh` requires a clean `main` equal to `origin/main`, creates the GitHub Release tagged on the DMG's commit, signs the DMG for Sparkle, updates `appcast.xml` and `Releases-changelog.md` (via `Scripts/update-feed.py`), commits and pushes them, and checks the DMG URL downloads. Run again after a failure half way, it finishes the job.

Conventions: tags and release titles are the plain version (`1.6.1`, no `v`); the asset is `DMGBuildNotarize-<version>.dmg`; `appcast.xml` has a single `<item>` whose description keeps the "What's New" history, newest first; don't edit its enclosure or version fields by hand. Keep `make-dmg.swift` compiling whenever `Services/Appdmg/` changes.

## Conventions and cautions

- User-visible strings use `String(localized:)` / `LocalizedStringKey`; add every new key to all five `Localizable.strings` and check them with `plutil -lint`. The Spanish file says "el DMG".
- Log messages in the pipeline are English only (not localized).
- Never run a real notarization (`notarytool submit`), `Scripts/release.sh`, `Scripts/publish.sh` or push/publish without the user's explicit OK: it uses their Apple credentials and is outward-facing.
- The user writes in Spanish; reply in Spanish.
