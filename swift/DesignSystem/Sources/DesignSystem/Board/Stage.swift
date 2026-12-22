import SwiftUI

/// Where a piece of work stands on a board, from left to right.
public enum Stage: String, Sendable, Hashable, CaseIterable {
    /// Not started: a dashed circle.
    case todo
    /// Being done: a rotating spinner.
    case running
    /// Waiting for an answer: a static orange dot.
    case blocked
    /// Done, waiting for someone to look: a grey check.
    case review
    /// Finished: a green check.
    case done

    /// The name of the stage: the title of its column and what VoiceOver says of its icon.
    public var titleResource: LocalizedStringResource {
        switch self {
        case .todo: LocalizedStringResource("To do", bundle: #bundle)
        case .running: LocalizedStringResource("In progress", bundle: #bundle)
        case .blocked: LocalizedStringResource("Blocked", bundle: #bundle)
        case .review: LocalizedStringResource("To review", bundle: #bundle)
        case .done: LocalizedStringResource("Complete", bundle: #bundle)
        }
    }

    /// The name of the stage, as a component takes it.
    public var title: String { String(localized: titleResource) }

    /// The symbol of the stage; the spinner and the dot are drawn rather than symbols.
    var symbol: Symbol? {
        switch self {
        case .running, .blocked: nil
        case .todo: .pending
        case .review, .done: .done
        }
    }
}

/// The icon of a stage.
public struct StageIcon: View {
    let stage: Stage
    let size: IconSize
    @Environment(\.theme) private var theme

    /// The icon of the given stage, at one of the icon sizes.
    public init(_ stage: Stage, size: IconSize = .small) {
        self.stage = stage
        self.size = size
    }

    public var body: some View {
        Group {
            switch stage {
            case .running: Spinner(size: size, tint: theme.textSecondary)
            case .blocked:
                Circle()
                    .fill(theme.attention)
                    .padding(Spacing.xxxs)
                    .frame(width: size.points, height: size.points)
            case .todo, .review, .done:
                if let symbol = stage.symbol {
                    Image(symbol)
                        .iconSize(size)
                        .foregroundStyle(stage == .done ? theme.success : theme.textSecondary)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stage.titleResource)
    }
}

#Preview("Light") {
    HStack(spacing: Spacing.l) { ForEach(Stage.allCases, id: \.self) { StageIcon($0, size: .medium) } }
        .previewSurface(.light)
}

#Preview("Dark") {
    HStack(spacing: Spacing.l) { ForEach(Stage.allCases, id: \.self) { StageIcon($0, size: .medium) } }
        .previewSurface(.dark)
}
