import SwiftUI

/// A grey line of a block of the sidebar: a small symbol and a subtitle.
struct SidebarMetaLine: View {
    let symbol: Symbol
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: Spacing.xxs) {
            Image(symbol)
                .iconSize(.small)
                .foregroundStyle(theme.textSecondary)
            Text(text)
                .textStyle(.subtitle)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(height: Size.sidebarLine)
    }
}

/// The rounded fill of a block of the sidebar, under the selected one and under the pointer, so
/// every clickable block answers the hover the same way.
struct SidebarSelection: ViewModifier {
    let isSelected: Bool
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, Spacing.xs)
            .background(isSelected || isHovered ? theme.fill : .clear, in: .rect(cornerRadius: Radius.small))
            .contentShape(.rect)
            .onHover { hovering in
                withAnimation(Motion.quick) { isHovered = hovering }
            }
    }
}
