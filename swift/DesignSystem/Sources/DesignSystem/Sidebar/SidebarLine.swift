import SwiftUI

/// A grey line of a block of the sidebar: a small symbol and a subtitle.
struct SidebarMetaLine: View {
    let symbol: Symbol
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: Spacing.xxs) {
            Image(symbol)
                .iconSlot(.small)
                .foregroundStyle(theme.textSecondary)
                .accessibilityHidden(true)
            Text(text)
                .textStyle(.subtitle)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(height: Size.sidebarLine)
    }
}

/// The rounded fill of a block of the sidebar: the fill under the selected one, a fainter one under
/// the pointer, so every clickable block answers the hover the same way and a hovered block never
/// looks selected.
struct SidebarSelection: ViewModifier {
    let isSelected: Bool
    @State private var isHovered = false
    @Environment(\.theme) private var theme
    @Environment(\.listRowIdentity) private var rowIdentity

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, Spacing.xs)
            .background {
                RoundedRectangle(cornerRadius: Radius.small)
                    .fill(fill)
                    .animation(Motion.quick, value: isSelected)
                    // A cell of a list reused for another row takes the fill of that row at once.
                    .id(rowIdentity)
            }
            .contentShape(.rect)
            .tracksHover($isHovered)
            // A cell of a list reused for another row leaves the hover of the row it showed.
            .onChange(of: rowIdentity) { isHovered = false }
    }

    private var fill: Color {
        if isSelected { return theme.fill }
        return isHovered ? theme.hoverFill : .clear
    }
}
