import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_timeline` (`TimelineCard`), mapped onto the design system: it draws its
/// fallback, hosts no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The timeline card laid out at width, in the state the reader left it in.
    static func timeline(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        fallback(entry, state: state, width: width, locale: locale)
    }

    /// The view the timeline card hosts in its slot: none.
    @MainActor
    static func timelineView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the timeline card sends: none.
    static func timelineAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the timeline card: it takes none.
    @MainActor
    static func performTimeline(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        false
    }
}
