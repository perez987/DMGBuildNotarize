# DMGBuildNotarize

![Xcode](https://img.shields.io/badge/Xcode-16+-blue.svg)
![Swift](https://img.shields.io/badge/Swift-5+-lavender.svg)
![Platform](https://img.shields.io/badge/macOS-14+-orange.svg)

DMGBuildNotarize is a simple Mac app that turns a signed `.app` bundle into a polished, signed, notarized `.dmg` file.

In plain terms: drop in your Mac app, choose where the DMG should go, click **Build DMG**, and let the app run the packaging and Apple notarization steps for you.

| |
|:----|
| ![Main window](Images/Windows.png) |

## Preface

The main credits for the core code go to *carbocation* (James Pirruccello), author of the source repository [DMGBuildNotarize](https://github.com/carbocation/DMGBuildNotarize).

These are my contributions to the project:

- Refresh SwiftUI glass styling and Dark Mode readability
- Build the DMG with a built-in Swift port of [appdmg](https://github.com/LinusU/node-appdmg):
   - No external tools, no `Node.js`, no `npm`, no Finder scripting and no Automation permission
   - Define the DMG window design through the `appdmg.json` file
   - Co-Authored-By: Claude Opus 5.5
- Add credentials persistence: add secure Keychain storage for app-specific passwords and UserDefaults persistence for notary credential fields
- Update the app icon asset following Apple guidelines
- Add explicit cancel/exit dismissal behavior to the settings view
- Improve workflow messaging with concise status updates
- Integrate error icon and text into log messages
- Add language system with language selector, integrated in Settings view
- Polish preferences UI and add in-app language selection with restart confirmation

## The built-in DMG builder

DMGBuildNotarize builds the DMG the way the free command-line tool [appdmg](https://github.com/LinusU/node-appdmg) by *LinusU* does: a JSON specification file describes the DMG window, and the DMG is built from it.

Earlier versions had two ways of styling the DMG window: an AppleScript + Finder workflow (from the original repository) and [create-dmg](https://github.com/sindresorhus/create-dmg), an external tool that needed Node.js. Both have been removed due to obvious issues:

- the Finder often failed to apply the DMG window layout on macOS Tahoe
- AppleScript required the user to grant permission in Privacy & Security → Automation, and applying the design was quite slow
- `create-dmg` had to be installed by the user, together with Node.js and npm.

DMGBuildNotarize now includes a Swift port of `appdmg (0.6.6)` and of the two packages that write the window layout (`ds-store` and `macos-alias`), all MIT licensed, so **it needs nothing besides Xcode's command-line tools**: no Node, no npm, on Apple Silicon and Intel Macs alike. It runs the same steps as appdmg with the same macOS tools (`hdiutil`, `ditto`, `tiffutil`) and writes the window layout directly into the DMG's `.DS_Store`, without scripting the Finder, so it works on all supported macOS version and needs no Automation permission. The log shows each step as appdmg does (`[ 1/13] Looking for target…` … `[13/13] Finalizing image…`).

The background of the DMG's Finder window is transparent to avoid issues with the vertical scroll bar when the path bar (or other) is shown or hidden; this ensures that the DMG window maintains its appearance regardless of which bars are displayed or hidden in the Finder.

### The appdmg.json file

The DMG window design is the same for every DMG, so DMGBuildNotarize ships one `appdmg.json` inside the app bundle (`DMGBuildNotarize/Services/Appdmg/appdmg.json` in the project). Nothing has to be placed anywhere by hand. For each DMG, DMGBuildNotarize fills in the volume `title` (the volume name set in the main window) and the `path` of the `file` entry (the `.app`), draws the arrow image named in `background`, and builds the DMG from it. The file keeps appdmg's format, so it also works with the `appdmg` CLI.

```json
{
  "title": "Set by DMGBuildNotarize",
  "background": "background.png",
  "icon-size": 128,
  "format": "ULFO",
  "filesystem": "APFS",
  "window": {
    "position": { "x": 200, "y": 120 },
    "size": { "width": 600, "height": 320 }
  },
  "contents": [
    { "x": 150, "y": 105, "type": "file", "path": "Set by DMGBuildNotarize.app" },
    { "x": 450, "y": 105, "type": "link", "path": "/Applications" }
  ]
}
```

#### Result

The resulting window, and the process is really fast:

- 2 icons: app and Applications link
- 128-point icons in a 600 × 320 window
- no background picture: only the icons and a grey arrow pointing from the app to the Applications link, drawn on a transparent image at 1x and 2x (the Finder shows the window white, in Light and Dark mode alike)
- the volume name is limited to 27 characters (a limit of the alias that points to the background)
- the DMG is signed in the next step with the identity set in Settings.

To change the design (window size, icon size or positions), edit `appdmg.json` and rebuild DMGBuildNotarize; the arrow follows the icon positions.

|     |
|:---:|
| ![DMG window](Images/Finder.png) |

### Settings window

Preferences UI and language selector have been restyled.  Settings and credential setup flows to match the visual treatment of the main window, and adds app-level language selection with restart confirmation. It also expands shipped localizations so the new selector can switch to additional supported languages. A **DMG Window** card sums up how the DMG is built and the design it gets.

---

## Original README

## The Problem

Shipping a Mac app outside the Mac App Store is more confusing than it looks.

Your app might run perfectly on your own computer, but another user can still see a scary macOS warning like "Apple cannot check it for malicious software." That usually means the app was not packaged, signed, notarized, or stapled correctly for public distribution.

Developers often have to remember a chain of command-line tools:

- `codesign` to check and sign code
- `hdiutil` to create the DMG
- a tool or script to make the DMG window look right
- `notarytool` to send the file to Apple
- `stapler` to attach Apple's approval ticket
- `spctl` and `hdiutil verify` to check the final result

Each tool is useful, but the full process is easy to get wrong.

## What This App Does

DMGBuildNotarize puts that whole flow into one small desktop app.

It:

- checks that your `.app` bundle looks valid
- checks that the app is signed with a Developer ID Application certificate
- creates a standard DMG with your app and an Applications shortcut
- styles the DMG Finder window with larger icons and a drag-to-Applications arrow, with the built-in Swift port of appdmg
- compresses the DMG
- signs the DMG
- submits the DMG to Apple for notarization
- staples the notarization ticket
- verifies the finished DMG

The goal is not to hide what is happening. The app shows each step and prints the command output, so you can still see what succeeded or failed.

When DMGBuildNotarize styles the Finder window, it automatically:

- reads the window design from the bundled `appdmg.json`
- draws a grey arrow from the app to the `Applications` shortcut on a transparent background
- positions the app and `Applications` shortcut for a left-to-right drag flow
- writes the icon view layout straight into the DMG's `.DS_Store`, without opening the Finder, before the image is detached and compressed

## Who It Is For

This is for developers who distribute Mac apps directly from a website, GitHub release, email, or any place outside the Mac App Store.

It is not a replacement for building or signing your app. Your `.app` should already be built and signed for distribution before you drop it into DMGBuildNotarize.

## Requirements

You need:

- DMGBuildNotarize runs on macOS 14.6+
- Xcode 16+ to build the project
- Apple Developer account
- Developer ID Application certificate in your Keychain
- `notarytool` Keychain profile

Nothing else: the DMG builder is built in (no Node.js, npm or `create-dmg`) and needs no Automation permission.

**notarytool profile**

If you do not already have a `notarytool` profile, open Settings in DMGBuildNotarize and use **Create or Validate Profile**. The default profile name is `DeveloperID`.

## How To Use

### In Xcode

First, make a distribution-signed copy of your app.

1. Open your Mac app project in Xcode.
2. Select your app target.
3. In **Signing & Capabilities**, choose your Apple Developer team.
4. Make sure Xcode can sign the app with a **Developer ID Application** certificate.
5. Choose **Product > Archive**.
6. When the archive appears in Organizer, choose **Distribute App**.
7. Choose **Direct Distribution**.
8. Xcode will upload the archive to Apple for notarization.
9. After about a minute, move your pointer over the app archive in Organizer.
10. Choose **Export App** when that option becomes available.
11. Find the exported `.app` bundle.

That exported `.app` is what you give to DMGBuildNotarize.

### In DMGBuildNotarize

Now turn that signed app into the final public DMG.

1. Open DMGBuildNotarize.
2. Open Settings and choose your Developer ID Application signing identity.
3. Create or validate your `notarytool` Keychain profile.
4. Drop your exported `.app` bundle onto the main window.
5. Choose the DMG name and output folder.
6. Click **Build DMG**.
7. Wait for every step to turn green.

When it finishes, the output file is the DMG you can upload to your release page.

## Build From Source

Clone the repo, open `DMGBuildNotarize.xcodeproj` in Xcode, and run the `DMGBuildNotarize` scheme.

To run the tests:

```sh
xcodebuild test -project DMGBuildNotarize.xcodeproj -scheme DMGBuildNotarize
```

## Updates

DMGBuildNotarize checks for new versions with [Sparkle](https://sparkle-project.org). Use **DMGBuildNotarize > Check for Updates…** to check now; otherwise Sparkle asks on the second launch whether to check automatically (once a week).

## Releasing (maintainers)

`Scripts/release.sh` archives the app, signs it with Developer ID, notarizes it and builds a signed, notarized and stapled `Distribute/DMGBuildNotarize-<version>.dmg`. The DMG is made with the app's own Swift port of appdmg, so it looks the same as the DMGs the app builds; no Node or npm needed. Then:

```sh
RELEASE_NOTES=$'First change\nSecond change' ./Scripts/publish.sh
```

creates the GitHub Release and updates the Sparkle feed (`appcast.xml`) and `Releases-changelog.md`. Raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` before each release. Both scripts explain their requirements at the top.

## Notes

Notarization still goes through Apple. That means the Apple account, certificate, app signature, and notarization profile all need to be valid.

DMGBuildNotarize helps by putting the steps in the right order and making failures easier to see.

## License

DMGBuildNotarize is available under the MIT License. See [LICENSE](LICENSE) for details.
