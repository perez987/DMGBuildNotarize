import SwiftUI

@main
struct DMGBuildNotarizeApp: App {
    @StateObject private var settings = AppSettings()
    @StateObject private var updater = UpdaterController()

    var body: some Scene {
        WindowGroup {
            ContentView(settings: settings)
                .frame(minWidth: 790, idealWidth: 790, maxWidth: 790, minHeight: 722, idealHeight: 722, maxHeight: 722)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    updater.checkForUpdates()
                }
                .keyboardShortcut("u", modifiers: .command)
                .disabled(!updater.canCheckForUpdates)
            }
        }

        Settings {
            SettingsView(settings: settings)
                .frame(width: 620)
                .frame(height: 550)
        }
    }
}
