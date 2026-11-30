import Foundation
import Observation
import Sparkle
import SwiftUI

/// Updater keeps the app up to date with Sparkle: it checks the feed of the latest release once a
/// day, and when the user asks. A build without the public key of the updates, any build but a
/// release, never checks.
///
/// The service needs nothing more: the new app embeds the new service, which the app registers
/// again at its next launch, since the build it embeds changed.
@MainActor
@Observable
final class Updater {
    /// Whether the user may start a check: not while one runs, nor in a build that never checks.
    private(set) var canCheck = false

    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private var observation: NSKeyValueObservation?

    init(bundle: Bundle = .main) {
        let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        controller = SPUStandardUpdaterController(
            startingUpdater: !key.isEmpty, updaterDelegate: nil, userDriverDelegate: nil)
        let update: @Sendable (SPUUpdater, NSKeyValueObservedChange<Bool>) -> Void = { [weak self] updater, _ in
            // Sparkle changes the property on the main thread.
            MainActor.assumeIsolated { self?.canCheck = updater.canCheckForUpdates }
        }
        observation = controller.updater.observe(
            \.canCheckForUpdates, options: [.initial, .new], changeHandler: update)
    }

    /// Checks for an update now, and shows what it finds.
    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}

/// The menu item that checks for an update.
struct CheckForUpdatesButton: View {
    let updater: Updater

    var body: some View {
        Button("Rechercher les mises à jour…") { updater.checkForUpdates() }
            .disabled(!updater.canCheck)
    }
}
