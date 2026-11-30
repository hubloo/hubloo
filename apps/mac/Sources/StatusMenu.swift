import AppKit
import DesignSystem
import ServiceSetup
import SwiftUI

/// The menu of the menu bar: open the window or the settings, see the service, check for updates,
/// quit.
struct StatusMenu: View {
    let updater: Updater
    @Environment(ServiceMonitor.self) private var monitor
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Ouvrir Hubloo") {
            openWindow(id: HomeView.windowID)
            NSApp.activate()
        }
        Button("Réglages…") {
            // The app may run without a window in front: the settings come to the front with it.
            NSApp.activate()
            openSettings()
        }
        Divider()
        Label {
            Text(monitor.health.line)
        } icon: {
            Image(Self.symbol(of: monitor.health.sign))
        }
        if monitor.health == .requiresApproval {
            Button("Autoriser le service…") { SMAppServiceInstaller.openSystemSettings() }
        }
        Divider()
        CheckForUpdatesButton(updater: updater)
        Button("Quitter Hubloo") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    /// The symbol of a sign of the service.
    private static func symbol(of sign: ServiceSign) -> Symbol {
        switch sign {
        case .starting: .pending
        case .attention: .warning
        case .running: .done
        case .unreachable: .failed
        }
    }
}
