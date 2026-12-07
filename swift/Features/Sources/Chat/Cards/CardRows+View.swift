import Composer
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_view` (`ViewCard`), mapped onto the design system: it draws its fallback,
/// hosts no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The view card laid out at width, in the state the reader left it in.
    static func view(_ entry: CardEntry, state: CardRowState, width: CGFloat, locale: Locale) -> RowLayout {
        fallback(entry, width: width)
    }

    /// The view the view card hosts in its slot: none.
    @MainActor
    static func viewView(_ entry: CardEntry, commands: any SessionCommands) -> AnyView? {
        nil
    }

    /// The answer the view card sends: none.
    static func viewAnswer(for entry: CardEntry) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the view card: it takes none.
    @MainActor
    static func performView(
        _ command: String, entry: CardEntry, state: inout CardRowState, commands: any SessionCommands
    ) -> Bool {
        false
    }
}
