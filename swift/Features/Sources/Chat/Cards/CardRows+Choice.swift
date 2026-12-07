import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `ask_choice` (`ChoiceCard`), mapped onto the design system: it draws its fallback,
/// hosts no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The choice card laid out at width, in the state the reader left it in.
    static func choice(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        fallback(entry, state: state, width: width, locale: locale)
    }

    /// The view the choice card hosts in its slot: none.
    @MainActor
    static func choiceView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the choice card sends: none.
    static func choiceAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the choice card: it takes none.
    @MainActor
    static func performChoice(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        false
    }
}
