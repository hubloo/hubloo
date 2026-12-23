import SwiftUI

/// A square icon button on a light fill, which changes under the pointer with its icon: the gear of
/// the settings at the bottom of the sidebar, the "+" of a new session at its top, the button of the
/// inspector at the other end of the header row. On the background of the window it is as high as the
/// header row, and its fill turns to the raised segment under the pointer. On a card it takes the form of
/// the icon buttons of the cards, the one of the "…" of a page (CardIconFace), so the corner of a card
/// looks the same whatever stands there.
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
            if isOnCard {
                CardIconFace(symbol: symbol, isLit: isHovered)
            } else {
                Image(symbol)
                    .iconSize(.large)
                    .foregroundStyle(isHovered ? theme.textPrimary : theme.textSecondary)
                    .frame(width: Size.profileBlock, height: Size.profileBlock)
                    .background(
                        isHovered ? theme.segmentSelected : theme.solidFill, in: .rect(cornerRadius: Radius.small)
                    )
                    .contentShape(.rect)
            }
        }
        .buttonStyle(.plain)
        .tracksHover($isHovered)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// CardIconFace is what a filled icon button of a card shows: its symbol on the grey of the card, both one
/// step darker once it is lit, under the pointer or while what it opens shows.
struct CardIconFace: View {
    let symbol: Symbol
    let isLit: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        Image(symbol)
            .iconSize(.medium)
            .foregroundStyle(isLit ? theme.textPrimary : theme.textSecondary)
            .frame(width: Size.iconButton, height: Size.iconButton)
            .background(
                isLit ? theme.surfaceSecondaryHover : theme.surfaceSecondary, in: .rect(cornerRadius: Radius.tight)
            )
            .contentShape(.rect)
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
