import Composer
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_table` (`TableCard`), mapped onto the design system: it draws its fallback,
/// hosts no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The table card laid out at width, in the state the reader left it in.
    static func table(_ entry: CardEntry, state: CardRowState, width: CGFloat, locale: Locale) -> RowLayout {
        fallback(entry, width: width)
    }

    /// The view the table card hosts in its slot: none.
    @MainActor
    static func tableView(_ entry: CardEntry, commands: any SessionCommands) -> AnyView? {
        nil
    }

    /// The answer the table card sends: none.
    static func tableAnswer(for entry: CardEntry) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the table card: it takes none.
    @MainActor
    static func performTable(
        _ command: String, entry: CardEntry, state: inout CardRowState, commands: any SessionCommands
    ) -> Bool {
        false
    }
}
