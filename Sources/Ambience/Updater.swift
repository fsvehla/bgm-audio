// Automatic updates with Sparkle. Feed URL and public key are in Info.plist.

import AppKit
import Sparkle

@MainActor
final class Updater {
    /// Owns the updater and Sparkle's own windows.
    private let controller: SPUStandardUpdaterController

    /// Starts scheduled update checks. Nil outside an app bundle (`swift run`),
    /// where there is nothing to update.
    init?() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    /// "Check for Updates…": Sparkle shows its own progress and result windows.
    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
