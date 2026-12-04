import Combine
import Sparkle

/// Wraps Sparkle's standard updater. It starts the updater (automatic checks follow
/// `SUScheduledCheckInterval` and the user's choice in Sparkle's first-run prompt) and
/// publishes whether "Check for Updates…" can run now. The feed is `SUFeedURL`
/// (appcast.xml on main of perez987/DMGBuildNotarize), signed with `SUPublicEDKey`.
final class UpdaterController: ObservableObject {
    private let controller: SPUStandardUpdaterController

    @Published private(set) var canCheckForUpdates = false

    init() {
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        controller.updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
    }

    func checkForUpdates() {
        controller.updater.checkForUpdates()
    }
}
