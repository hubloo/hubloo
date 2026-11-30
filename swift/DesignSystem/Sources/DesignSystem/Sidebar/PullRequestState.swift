import SwiftUI

/// The state of a pull request, shown by the color of its icon.
public enum PullRequestState: Sendable, Hashable, CaseIterable {
    case draft
    case open
    case merged
    case closed

    /// The symbol of the state.
    public var symbol: Symbol {
        self == .merged ? .merged : .pullRequest
    }

    func color(in theme: Theme) -> Color {
        switch self {
        case .draft: theme.textSecondary
        case .open: theme.success
        case .merged: theme.merged
        case .closed: theme.danger
        }
    }

    var label: String {
        switch self {
        case .draft: "Brouillon"
        case .open: "Ouverte"
        case .merged: "Fusionnée"
        case .closed: "Fermée"
        }
    }
}

/// The icon of a pull request, in the color of its state.
public struct PullRequestIcon: View {
    let state: PullRequestState
    let size: IconSize
    @Environment(\.theme) private var theme

    /// The icon of the given state, at one of the icon sizes.
    public init(_ state: PullRequestState, size: IconSize = .small) {
        self.state = state
        self.size = size
    }

    public var body: some View {
        Image(state.symbol)
            .iconSize(size)
            .foregroundStyle(state.color(in: theme))
            .accessibilityLabel(state.label)
    }
}

#Preview("Light") {
    HStack(spacing: Spacing.l) {
        ForEach(PullRequestState.allCases, id: \.self) { PullRequestIcon($0, size: .medium) }
    }
    .previewSurface(.light)
}

#Preview("Dark") {
    HStack(spacing: Spacing.l) {
        ForEach(PullRequestState.allCases, id: \.self) { PullRequestIcon($0, size: .medium) }
    }
    .previewSurface(.dark)
}
