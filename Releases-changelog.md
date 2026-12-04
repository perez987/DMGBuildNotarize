# Releases Changelog

## 1.6.1 - Dec 4, 2026

- Add Sparkle updater system (Swift Package Manager)
- Add scripts to automate the creation of releases and the publishing of DMGs

## 1.6.0 - Nov 29, 2026

- App is notarized by Apple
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
