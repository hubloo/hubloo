import SwiftUI

/// QuietButton is a word of a page that acts, without a fill: grey, and of the main color under the
/// pointer. A place of the path to a page, "See all" at the end of the line of a section.
public struct QuietButton: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false

    /// The word title, which runs action.
    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(title)
                .textStyle(.heading, tone: isHovered ? .primary : .secondary, weight: .regular)
                .lineLimit(1)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
    }
}

#Preview("Light") { QuietButton("See all") {}.previewSurface(.light) }

#Preview("Dark") { QuietButton("See all") {}.previewSurface(.dark) }
