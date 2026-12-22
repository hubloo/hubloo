import SwiftUI

/// SidebarBackButton is the "‹ api" line above what a place of the sidebar holds, the sessions of a
/// project or the sub-tasks of a task, back to the list the place is in.
public struct SidebarBackButton: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// SidebarBackButton goes back with action, under the given title.
    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.xs) {
                Image(.chevronLeft)
                    .iconSize(.small)
                    .foregroundStyle(theme.textSecondary)
                Text(title)
                    .textStyle(.heading)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, Spacing.xs)
            .padding(.horizontal, Spacing.sm)
            .background(isHovered ? theme.fill : .clear, in: .rect(cornerRadius: Radius.small))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
        .accessibilityLabel(LocalizedStringResource("Back", bundle: #bundle))
        .accessibilityValue(title)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
#Preview("Light") { SidebarBackButton("api") {}.previewSurface(.light, on: .background, width: Size.sidebar) }

#Preview("Dark") { SidebarBackButton("api") {}.previewSurface(.dark, on: .background, width: Size.sidebar) }
// swiftlint:enable design_system_text
