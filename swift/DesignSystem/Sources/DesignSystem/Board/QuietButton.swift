import SwiftUI

/// QuietButton is a text of a page that acts, without a fill: grey, and of the main color on a light
/// fill under the pointer. A place of the path to a page, "See all" at the end of the line of a section,
/// the line an empty section is filled with.
public struct QuietButton: View {
    let title: String
    let style: TextStyle
    let fillsWidth: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// The text title, which runs action; fillsWidth lets a click anywhere on its line run it.
    public init(
        _ title: String, style: TextStyle = .heading, fillsWidth: Bool = false, action: @escaping () -> Void
    ) {
        self.title = title
        self.style = style
        self.fillsWidth = fillsWidth
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(title)
                .textStyle(style, tone: isHovered ? .primary : .secondary, weight: .regular)
                .lineLimit(1)
                .padding(.horizontal, Spacing.xs)
                .padding(.vertical, Spacing.xxxs)
                .background(isHovered ? theme.hoverFill : .clear, in: .rect(cornerRadius: Radius.tight))
                .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .tracksHover($isHovered)
        // The text, not its padding, stands on the edge of the page.
        .padding(.horizontal, -Spacing.xs)
        .padding(.vertical, -Spacing.xxxs)
    }
}

private struct QuietButtonPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            QuietButton("See all") {}
            QuietButton("Add a sub-task…", style: .text, fillsWidth: true) {}
        }
    }
}

#Preview("Light") { QuietButtonPreview().previewSurface(.light) }

#Preview("Dark") { QuietButtonPreview().previewSurface(.dark) }
