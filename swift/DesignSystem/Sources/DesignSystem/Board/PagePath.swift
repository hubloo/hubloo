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
        // Wide enough for the fill of a step under the pointer to clear the chevrons.
        HStack(spacing: Spacing.s) {
            ForEach(steps) { step in
                QuietButton(step.title, action: step.open)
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
