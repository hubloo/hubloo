import SwiftUI

/// The state of a session, an agent, a check or a task, shown as an icon and never as a word. Only
/// `working` moves, with a rotation; nothing pulses.
public enum ActivityStatus: Sendable, Hashable, CaseIterable {
    /// Waiting to start: a dashed circle.
    case pending
    /// The agent is working, a check is running: a rotating spinner.
    case working
    /// Something new to read: a static orange dot, gone once read.
    case unread
    /// Finished: a green check.
    case done
    /// Failed: a red cross.
    case failed
    /// Stopped before the end: a struck circle.
    case cancelled
    /// Not run: an arrow passing over.
    case skipped
    /// A task not started yet: an empty box.
    case taskPending
    /// The task in progress: a half-filled box.
    case taskActive
    /// A task done: a checked box.
    case taskDone

    /// The symbol of the state; `working` and `unread` are drawn rather than symbols.
    public var symbol: Symbol? {
        switch self {
        case .working, .unread: nil
        case .pending: .pending
        case .done: .done
        case .failed: .failed
        case .cancelled: .cancelled
        case .skipped: .skipped
        case .taskPending: .taskPending
        case .taskActive: .taskActive
        case .taskDone: .taskDone
        }
    }

    var label: String {
        switch self {
        case .pending: "En attente"
        case .working: "En cours"
        case .unread: "Non lu"
        case .done: "Terminé"
        case .failed: "Échec"
        case .cancelled: "Annulé"
        case .skipped: "Ignoré"
        case .taskPending: "À faire"
        case .taskActive: "En cours"
        case .taskDone: "Fait"
        }
    }

    func color(in theme: Theme) -> Color {
        switch self {
        case .pending, .cancelled, .skipped, .taskPending: theme.textSecondary
        case .working, .taskActive: theme.accent
        case .unread: theme.attention
        case .done, .taskDone: theme.success
        case .failed: theme.danger
        }
    }
}

/// The icon of a status. A session with nothing to say passes no status and shows nothing.
public struct StatusIcon: View {
    let status: ActivityStatus
    let size: IconSize
    @Environment(\.theme) private var theme

    /// The icon of the given status, at one of the icon sizes.
    public init(_ status: ActivityStatus, size: IconSize = .small) {
        self.status = status
        self.size = size
    }

    public var body: some View {
        switch status {
        case .working:
            Spinner(size: size)
        case .unread:
            Circle()
                .fill(theme.attention)
                .padding(Spacing.xxxs)
                .frame(width: size.points, height: size.points)
                .accessibilityLabel(status.label)
        default:
            if let symbol = status.symbol {
                Image(symbol)
                    .iconSize(size)
                    .foregroundStyle(status.color(in: theme))
                    .accessibilityLabel(status.label)
            }
        }
    }
}

#Preview("Light") {
    VStack(spacing: Spacing.m) {
        HStack(spacing: Spacing.l) { ForEach(ActivityStatus.allCases, id: \.self) { StatusIcon($0) } }
        HStack(spacing: Spacing.l) { ForEach(ActivityStatus.allCases, id: \.self) { StatusIcon($0, size: .medium) } }
    }
    .previewSurface(.light)
}

#Preview("Dark") {
    VStack(spacing: Spacing.m) {
        HStack(spacing: Spacing.l) { ForEach(ActivityStatus.allCases, id: \.self) { StatusIcon($0) } }
        HStack(spacing: Spacing.l) { ForEach(ActivityStatus.allCases, id: \.self) { StatusIcon($0, size: .medium) } }
    }
    .previewSurface(.dark)
}
