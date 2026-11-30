import AppKit
import ServiceSetup
import SwiftUI

/// The menu of the menu bar: open the window, see the service, check for updates, quit.
struct StatusMenu: View {
    let updater: Updater
    @Environment(ServiceMonitor.self) private var monitor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Ouvrir Hubloo") {
            openWindow(id: HomeView.windowID)
            NSApp.activate()
        }
        Divider()
        service
        if monitor.health == .requiresApproval {
            Button("Autoriser le service…") { SMAppServiceInstaller.openSystemSettings() }
        }
        Divider()
        CheckForUpdatesButton(updater: updater)
        Button("Quitter Hubloo") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    /// The service, its state as the icon of the item.
    @ViewBuilder private var service: some View {
        switch monitor.health {
        case .installing:
            Label("Service", systemImage: "circle.dotted")
        case .requiresApproval:
            Label("Service", systemImage: "exclamationmark.triangle.fill")
        case .running(let machine):
            Label("\(machine.name) · \(machine.version)", systemImage: "checkmark.circle.fill")
        case .unreachable:
            Label("Service", systemImage: "xmark.circle.fill")
        }
    }
}
