import SwiftUI

/// A square icon button on a light fill, which changes under the pointer with its icon: the gear of
/// the settings at the bottom of the sidebar, the "+" of a new session at its top, the button of the
/// inspector at the other end of the header row. Its fill is opaque, so the button looks the same on
/// the background and on a card. Under the pointer the fill turns to the raised segment on the
/// background; on a card, whose surface that segment would melt into, it darkens.
public struct SquareIconButton: View {
    let symbol: Symbol
    let help: String
    let isOnCard: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// A button with the given symbol; the help is its tooltip and its accessibility label. isOnCard
    /// says it lies on a card rather than on the background of the window.
    public init(_ symbol: Symbol, help: String, isOnCard: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.isOnCard = isOnCard
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(symbol)
                .iconSize(.large)
                .foregroundStyle(isHovered ? theme.textPrimary : theme.textSecondary)
                .frame(width: Size.profileBlock, height: Size.profileBlock)
                .background(fill, in: .rect(cornerRadius: Radius.small))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
        .help(help)
        .accessibilityLabel(help)
    }

    private var fill: Color {
        guard isHovered else { return theme.solidFill }
        return isOnCard ? theme.strongFill : theme.segmentSelected
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
#Preview("Light") {
    VStack(spacing: Spacing.m) {
        HStack {
            SquareIconButton(.plus, help: "New session") {}
            SquareIconButton(.settings, help: "Settings") {}
            SquareIconButton(.inspector, help: "Hide inspector") {}
        }
        SquareIconButton(.inspector, help: "Show inspector", isOnCard: true) {}
            .padding(Spacing.s)
            .surface(.card)
    }
    .previewSurface(.light, on: .background, width: Size.sidebar)
}

#Preview("Dark") {
    VStack(spacing: Spacing.m) {
        HStack {
            SquareIconButton(.plus, help: "New session") {}
            SquareIconButton(.settings, help: "Settings") {}
            SquareIconButton(.inspector, help: "Hide inspector") {}
        }
        SquareIconButton(.inspector, help: "Show inspector", isOnCard: true) {}
            .padding(Spacing.s)
            .surface(.card)
    }
    .previewSurface(.dark, on: .background, width: Size.sidebar)
}
// swiftlint:enable design_system_text
