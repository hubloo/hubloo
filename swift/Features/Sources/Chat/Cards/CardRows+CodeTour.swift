import Composer
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `code_tour` (`CodeTourCard`), mapped onto the design system: it draws its fallback,
/// hosts no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The code tour card laid out at width, in the state the reader left it in.
    static func codeTour(_ entry: CardEntry, state: CardRowState, width: CGFloat, locale: Locale) -> RowLayout {
        fallback(entry, width: width)
    }

    /// The view the code tour card hosts in its slot: none.
    @MainActor
    static func codeTourView(_ entry: CardEntry, commands: any SessionCommands) -> AnyView? {
        nil
    }

    /// The answer the code tour card sends: none.
    static func codeTourAnswer(for entry: CardEntry) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the code tour card: it takes none.
    @MainActor
    static func performCodeTour(
        _ command: String, entry: CardEntry, state: inout CardRowState, commands: any SessionCommands
    ) -> Bool {
        false
    }
}
