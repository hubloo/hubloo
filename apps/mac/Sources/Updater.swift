import Foundation
import Observation
import Sparkle
import SwiftUI

/// Updater keeps the app up to date with Sparkle: it checks the feed of the updates once a day, and
/// when the user asks. A build without a feed or without the public key of the updates never checks
/// (Hubloo.xcconfig), nor does an updater told not to, as a scratch instance's.
///
/// The service needs nothing more: the new app embeds the new service, which the app registers
/// again at its next launch, since the build it embeds changed.
@MainActor
@Observable
final class Updater {
    /// Whether the build has a feed and a key: a build that never checks shows no menu item for it.
    let isConfigured: Bool
    /// Whether the user may start a check: not while one runs, nor in a build that never checks.
    private(set) var canCheck = false

    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private var observation: NSKeyValueObservation?

    init(bundle: Bundle = .main, checks: Bool = true) {
        isConfigured =
            checks
            && ["SUFeedURL", "SUPublicEDKey"].allSatisfy { key in
                (bundle.object(forInfoDictionaryKey: key) as? String)?.isEmpty == false
            }
        controller = SPUStandardUpdaterController(
            startingUpdater: isConfigured, updaterDelegate: nil, userDriverDelegate: nil)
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
        if updater.isConfigured {
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.canCheck)
        }
    }
}
