import Composer
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_metrics` (`MetricsCard`), mapped onto the design system: it draws its
/// fallback, hosts no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The metrics card laid out at width, in the state the reader left it in.
    static func metrics(_ entry: CardEntry, state: CardRowState, width: CGFloat, locale: Locale) -> RowLayout {
        fallback(entry, width: width)
    }

    /// The view the metrics card hosts in its slot: none.
    @MainActor
    static func metricsView(_ entry: CardEntry, commands: any SessionCommands) -> AnyView? {
        nil
    }

    /// The answer the metrics card sends: none.
    static func metricsAnswer(for entry: CardEntry) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the metrics card: it takes none.
    @MainActor
    static func performMetrics(
        _ command: String, entry: CardEntry, state: inout CardRowState, commands: any SessionCommands
    ) -> Bool {
        false
    }
}
