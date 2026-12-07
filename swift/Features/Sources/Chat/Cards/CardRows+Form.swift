import Composer
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `ask_form` (`FormCard`), mapped onto the design system: it draws its fallback, hosts
/// no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The form card laid out at width, in the state the reader left it in.
    static func form(_ entry: CardEntry, state: CardRowState, width: CGFloat, locale: Locale) -> RowLayout {
        fallback(entry, width: width)
    }

    /// The view the form card hosts in its slot: none.
    @MainActor
    static func formView(_ entry: CardEntry, commands: any SessionCommands) -> AnyView? {
        nil
    }

    /// The answer the form card sends: none.
    static func formAnswer(for entry: CardEntry) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the form card: it takes none.
    @MainActor
    static func performForm(
        _ command: String, entry: CardEntry, state: inout CardRowState, commands: any SessionCommands
    ) -> Bool {
        false
    }
}
