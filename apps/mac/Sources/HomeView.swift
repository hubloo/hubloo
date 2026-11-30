import DesignSystem
import Kit
import SwiftUI

/// The first screen: it tells whether the service of this Mac answers.
struct HomeView: View {
    @State private var state: ServiceState = .checking
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: Spacing.s) {
            Text("Hubloo").textStyle(.title)
            Text(state.label).textStyle(.subtitle)
        }
        .padding(Spacing.xl)
        .frame(minWidth: 480, minHeight: 320)
        .background(theme.background)
        .task { state = await ServiceState.check(.localMachine) }
    }
}

/// Whether the service of a machine answers, and its build.
enum ServiceState: Equatable {
    case checking
    case running(machine: String, version: String)
    case unreachable

    var label: String {
        switch self {
        case .checking: "Connexion au service…"
        case .running(let machine, let version): "\(machine) · service \(version)"
        case .unreachable: "Le service de ce Mac ne répond pas"
        }
    }

    static func check(_ transport: UnixSocketTransport) async -> ServiceState {
        do {
            let machine = try await ServiceClient(transport: transport).machine()
            return .running(machine: machine.name, version: machine.version)
        } catch {
            return .unreachable
        }
    }
}
