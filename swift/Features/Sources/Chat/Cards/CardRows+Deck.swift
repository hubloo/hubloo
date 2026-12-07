import Composer
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `present` (`DeckCard`), mapped onto the design system: it draws its fallback, hosts
/// no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The deck card laid out at width, in the state the reader left it in.
    static func deck(_ entry: CardEntry, state: CardRowState, width: CGFloat, locale: Locale) -> RowLayout {
        fallback(entry, width: width)
    }

    /// The view the deck card hosts in its slot: none.
    @MainActor
    static func deckView(_ entry: CardEntry, commands: any SessionCommands) -> AnyView? {
        nil
    }

    /// The answer the deck card sends: none.
    static func deckAnswer(for entry: CardEntry) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the deck card: it takes none.
    @MainActor
    static func performDeck(
        _ command: String, entry: CardEntry, state: inout CardRowState, commands: any SessionCommands
    ) -> Bool {
        false
    }
}
