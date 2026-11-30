import DesignSystem
import ServiceSetup
import SwiftUI

/// The first screen: where the service of this Mac stands.
struct HomeView: View {
    /// The identifier of the window, for the menu bar to open it again.
    static let windowID = "main"

    @Environment(ServiceMonitor.self) private var monitor
    @Environment(\.theme) private var theme
    @State private var approvalDismissed = false

    var body: some View {
        VStack(spacing: Spacing.s) {
            Text("Hubloo").textStyle(.title)
            ServiceIndicator(health: monitor.health) { approvalDismissed = false }
        }
        .padding(Spacing.xl)
        .frame(minWidth: 480, minHeight: 320)
        .background(theme.background)
        .sheet(isPresented: approvalPresented) { ApprovalSheet() }
    }

    /// The approval sheet shows while the service waits for the user, until they dismiss it.
    private var approvalPresented: Binding<Bool> {
        Binding(
            get: { monitor.health == .requiresApproval && !approvalDismissed },
            set: { approvalDismissed = !$0 })
    }
}

/// The state of the service as an icon, with the machine it runs on once it answers.
struct ServiceIndicator: View {
    let health: ServiceHealth
    let approve: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: Spacing.xs) {
            switch health {
            case .installing:
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Installation du service")
            case .requiresApproval:
                icon("exclamationmark.triangle.fill", theme.attention, label: "Le service attend ton autorisation")
                Button("Autoriser…", action: approve)
            case .running(let machine):
                icon("checkmark.circle.fill", theme.success, label: "Le service de ce Mac répond")
                Text("\(machine.name) · \(machine.version)").textStyle(.subtitle)
            case .unreachable:
                icon("xmark.circle.fill", theme.danger, label: "Le service de ce Mac ne répond pas")
            }
        }
    }

    private func icon(_ symbol: String, _ color: Color, label: String) -> some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .textStyle(.heading)
            .help(label)
            .accessibilityLabel(label)
    }
}
