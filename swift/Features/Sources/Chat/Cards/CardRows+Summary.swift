import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `complete_session` (`SummaryCard`), mapped onto the design system: it draws its
/// fallback, hosts no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The summary card laid out at width, in the state the reader left it in.
    static func summary(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        fallback(entry, state: state, width: width, locale: locale)
    }

    /// The view the summary card hosts in its slot: none.
    @MainActor
    static func summaryView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the summary card sends: none.
    static func summaryAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the summary card: it takes none.
    @MainActor
    static func performSummary(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        false
    }
}
