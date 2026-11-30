import SwiftUI

/// The size of a change: "+48" in green and "−24" in red. A side at zero is left out, and nothing
/// is shown for no change at all.
public struct DiffStats: View {
    let added: Int
    let removed: Int
    let style: TextStyle

    /// The counts of added and removed lines, in the given text style.
    public init(added: Int, removed: Int, style: TextStyle = .subtitle) {
        self.added = added
        self.removed = removed
        self.style = style
    }

    public var body: some View {
        if added > 0 || removed > 0 {
            HStack(spacing: Spacing.xxs) {
                if added > 0 {
                    Text(Format.added(added)).textStyle(style, tone: .addition)
                }
                if removed > 0 {
                    Text(Format.removed(removed)).textStyle(style, tone: .removal)
                }
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(AccessibilityText.diff(added: added, removed: removed) ?? "")
        }
    }
}

#Preview("Light") {
    VStack(alignment: .leading, spacing: Spacing.s) {
        DiffStats(added: 48, removed: 24)
        DiffStats(added: 1, removed: 0, style: .heading)
        DiffStats(added: 0, removed: 3)
    }
    .previewSurface(.light)
}

#Preview("Dark") {
    VStack(alignment: .leading, spacing: Spacing.s) {
        DiffStats(added: 48, removed: 24)
        DiffStats(added: 1, removed: 0, style: .heading)
        DiffStats(added: 0, removed: 3)
    }
    .previewSurface(.dark)
}
