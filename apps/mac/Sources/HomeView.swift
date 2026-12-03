import Chat
import Composer
import DesignSystem
import FeatureCore
import Inspector
import Kit
import ModuleViews
import ServiceSetup
import Shell
import SwiftUI

/// The main window: the sessions, their chat and their inspector. While the service of this Mac does
/// not run, its state shows in a corner, and the approval sheet asks the user to allow it; once it
/// runs, the store follows it.
struct HomeView: View {
    /// The identifier of the window, for the menu bar to open it again.
    static let windowID = "main"

    @Environment(ServiceMonitor.self) private var monitor
    @Environment(AppServices.self) private var services
    @State private var approvalDismissed = false

    @Environment(\.theme) private var theme
    /// The keys the machines must hold, for the secrets of a session relaunched.
    @Environment(\.pinnedKeys) private var pinnedKeys

    var body: some View {
        Group {
            // The window waits for the secret store, which the new session sends its secrets from.
            if let secrets = services.secrets {
                HublooWindow(secrets: secrets.store) { sessionID in
                    ChatScreen(
                        sessionID: sessionID, store: services.store, relaunch: relaunch(secrets.store),
                        settings: services.settings
                    )
                    .id(sessionID)
                } inspector: { sessionID in
                    InspectorScreen(sessionID: sessionID, store: services.store) { states in
                        InspectorModulesView(
                            InspectorModule.blocks(states),
                            machineStatus: services.machines.remoteStatus(ofSession: sessionID))
                    }
                    .environment(\.moduleActions, services.moduleActions)
                    .id(sessionID)
                }
            } else {
                theme.background
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !isRunning {
                ServiceIndicator(health: monitor.health, reason: monitor.unreachableReason) {
                    approvalDismissed = false
                }
                .padding(.vertical, Spacing.xs)
                .padding(.horizontal, Spacing.sm)
                .surface(.card)
                .padding(Spacing.l)
            }
        }
        .sheet(isPresented: approvalPresented) { ApprovalSheet() }
        .onOpenURL { services.open($0) }
        .task(id: isRunning) {
            if isRunning { await services.connectLocalMachine() }
        }
    }

    /// relaunch builds the snapshot of the settings of the user, with the secrets of secrets as the
    /// machine of the session takes them, for a message relaunching an imported session, and records
    /// when the app relaunched it.
    private func relaunch(_ secrets: any SecretStore) -> Relaunch {
        let builder = SessionSettingsBuilder(secrets: secrets)
        let settings = services.settings
        let store = services.store
        let pins = pinnedKeys
        return Relaunch(
            settings: { machineID in
                try await store.prepare(
                    builder.build(from: settings.settings), for: machineID,
                    pinnedKeyID: pins.pinnedKeyID(of: machineID))
            },
            relaunched: { settings.recordRelaunch(of: $0) })
    }

    private var isRunning: Bool {
        if case .running = monitor.health { return true }
        return false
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
    /// Why the service is unreachable, when the app can tell.
    let reason: String?
    let approve: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: Spacing.xs) {
            switch health {
            case .installing:
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Installing the service")
            case .requiresApproval:
                icon(
                    "exclamationmark.triangle.fill", theme.attention,
                    label: String(localized: "The service is waiting for your approval"))
                Button("Allow…", action: approve)
            case .running(let machine):
                icon(
                    "checkmark.circle.fill", theme.success, label: String(localized: "This Mac’s service is responding")
                )
                Text(verbatim: "\(machine.name) · \(machine.version)").textStyle(.subtitle)
            case .unreachable:
                icon(
                    "xmark.circle.fill", theme.danger,
                    label: reason ?? String(localized: "This Mac’s service isn’t responding"))
                if let reason {
                    Text(reason).textStyle(.subtitle, tone: .secondary)
                }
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
