import SwiftUI

/// PageStep is a place of the path to a page: its name and what a click on it opens.
public struct PageStep: Identifiable {
    public let id: String
    let title: String
    let open: () -> Void

    /// The place of the given name, opened by open.
    public init(id: String, title: String, open: @escaping () -> Void) {
        self.id = id
        self.title = title
        self.open = open
    }
}

/// PagePath is the path to a page: every place above it, grey and clickable, then the page.
public struct PagePath: View {
    let steps: [PageStep]
    let current: String
    @Environment(\.theme) private var theme

    /// The path through steps to current.
    public init(_ steps: [PageStep], current: String) {
        self.steps = steps
        self.current = current
    }

    public var body: some View {
        HStack(spacing: Spacing.xs) {
            ForEach(steps) { step in
                PagePathStep(step: step)
                Image(.chevronRight)
                    .iconSize(.small)
                    .imageScale(.small)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityHidden(true)
            }
            Text(current).textStyle(.heading).lineLimit(1)
        }
    }
}

private struct PagePathStep: View {
    let step: PageStep
    @State private var isHovered = false

    var body: some View {
        Button(action: step.open) {
            Text(step.title)
                .textStyle(.heading, tone: isHovered ? .primary : .secondary, weight: .regular)
                .lineLimit(1)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct PagePathPreview: View {
    var body: some View {
        PagePath([PageStep(id: "1", title: "Home") {}, PageStep(id: "2", title: "Share a ride") {}], current: "Dev")
    }
}

#Preview("Light") { PagePathPreview().previewSurface(.light, width: Size.chatMinimum) }

#Preview("Dark") { PagePathPreview().previewSurface(.dark, width: Size.chatMinimum) }
// swiftlint:enable design_system_text
