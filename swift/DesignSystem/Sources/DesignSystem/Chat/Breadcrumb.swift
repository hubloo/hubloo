import SwiftUI

/// The path back from a nested conversation: "‹ Session › Explore", the parent in grey and
/// clickable, the current place in the primary color. Never a blue link.
public struct Breadcrumb: View {
    let parent: String
    let current: String
    let onBack: () -> Void
    @Environment(\.theme) private var theme

    /// The path from the given parent, which the click goes back to, to the current place.
    public init(parent: String, current: String, onBack: @escaping () -> Void) {
        self.parent = parent
        self.current = current
        self.onBack = onBack
    }

    public var body: some View {
        HStack(spacing: Spacing.xs) {
            Button(action: onBack) {
                HStack(spacing: Spacing.xxs) {
                    Image(.chevronLeft)
                        .iconSize(.small)
                        .accessibilityHidden(true)
                    Text(parent)
                        .textStyle(.heading, tone: .secondary, weight: .regular)
                        .lineLimit(1)
                }
                .foregroundStyle(theme.textSecondary)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            Image(.chevronRight)
                .iconSize(.small)
                .imageScale(.small)
                .foregroundStyle(theme.textSecondary)
            Text(current)
                .textStyle(.heading)
                .lineLimit(1)
        }
    }
}

#Preview("Light") {
    Breadcrumb(parent: "Auth in a middleware", current: "Explore") {}.previewSurface(.light)
}

#Preview("Dark") {
    Breadcrumb(parent: "Auth in a middleware", current: "Explore") {}.previewSurface(.dark)
}
