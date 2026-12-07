import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `code_tour` (`CodeTourCard`), mapped onto the design system: it draws its fallback,
/// hosts no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The code tour card laid out at width, in the state the reader left it in.
    static func codeTour(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        fallback(entry, state: state, width: width, locale: locale)
    }

    /// The view the code tour card hosts in its slot: none.
    @MainActor
    static func codeTourView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the code tour card sends: none.
    static func codeTourAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the code tour card: it takes none.
    @MainActor
    static func performCodeTour(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        false
    }
}
