import Composer
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_diff` (`DiffCard`), mapped onto the design system: it draws its fallback,
/// hosts no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The diff card laid out at width, in the state the reader left it in.
    static func diff(_ entry: CardEntry, state: CardRowState, width: CGFloat, locale: Locale) -> RowLayout {
        fallback(entry, width: width)
    }

    /// The view the diff card hosts in its slot: none.
    @MainActor
    static func diffView(_ entry: CardEntry, commands: any SessionCommands) -> AnyView? {
        nil
    }

    /// The answer the diff card sends: none.
    static func diffAnswer(for entry: CardEntry) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the diff card: it takes none.
    @MainActor
    static func performDiff(
        _ command: String, entry: CardEntry, state: inout CardRowState, commands: any SessionCommands
    ) -> Bool {
        false
    }
}
