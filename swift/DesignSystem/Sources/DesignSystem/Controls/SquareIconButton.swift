import SwiftUI

/// A square icon button on a light fill, which darkens under the pointer with its icon: the gear of
/// the settings at the bottom of the sidebar, the "+" of a new session at its top.
public struct SquareIconButton: View {
    let symbol: Symbol
    let help: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// A button with the given symbol; the help is its tooltip and its accessibility label.
    public init(_ symbol: Symbol, help: String, action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(symbol)
                .iconSize(.large)
                .foregroundStyle(isHovered ? theme.textPrimary : theme.textSecondary)
                .frame(width: Size.profileBlock, height: Size.profileBlock)
                .background(isHovered ? theme.segmentSelected : theme.fill, in: .rect(cornerRadius: Radius.small))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
#Preview("Light") {
    HStack {
        SquareIconButton(.plus, help: "New session") {}
        SquareIconButton(.settings, help: "Settings") {}
    }
    .previewSurface(.light, on: .background, width: Size.sidebar)
}

#Preview("Dark") {
    HStack {
        SquareIconButton(.plus, help: "New session") {}
        SquareIconButton(.settings, help: "Settings") {}
    }
    .previewSurface(.dark, on: .background, width: Size.sidebar)
}
// swiftlint:enable design_system_text
