import Foundation

/// ServiceSign is the sign the menu bar draws beside the service: the app turns it into a symbol of
/// the design system.
public enum ServiceSign: Equatable, Sendable {
    /// Being registered, or starting.
    case starting
    /// Waiting for something only the user can do.
    case attention
    /// Answering.
    case running
    /// Silent.
    case unreachable
}

extension ServiceHealth {
    /// sign is the sign of the health.
    public var sign: ServiceSign {
        switch self {
        case .installing: .starting
        case .requiresApproval: .attention
        case .running: .running
        case .unreachable: .unreachable
        }
    }

    /// line is the line of the service in the menu bar: the machine and the build of a service that
    /// answers, else the word alone, the sign telling the rest.
    public var line: String {
        guard case .running(let machine) = self else { return String(localized: "Service", bundle: #bundle) }
        return "\(machine.name) · \(machine.version)"
    }
}
