import SwiftUI

/// StateBadge is the state of what a row or a button names, drawn as a symbol alone, as a machine
/// that is not connected: its label is what VoiceOver reads and the pointer shows.
public struct StateBadge: Sendable, Equatable {
    public let symbol: Symbol
    public let label: String

    /// StateBadge shows symbol, which label says in words.
    public init(_ symbol: Symbol, label: String) {
        self.symbol = symbol
        self.label = label
    }

    /// image draws the symbol of the badge in tint, at size.
    @MainActor
    func image(tint: Color, size: IconSize) -> some View {
        Image(symbol)
            .iconSize(size)
            .foregroundStyle(tint)
            .help(label)
            .accessibilityLabel(label)
    }
}
