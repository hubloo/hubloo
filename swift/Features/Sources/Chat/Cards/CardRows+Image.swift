import Composer
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_image` (`ImageCard`), mapped onto the design system: it draws its fallback,
/// hosts no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The image card laid out at width, in the state the reader left it in.
    static func image(_ entry: CardEntry, state: CardRowState, width: CGFloat, locale: Locale) -> RowLayout {
        fallback(entry, width: width)
    }

    /// The view the image card hosts in its slot: none.
    @MainActor
    static func imageView(_ entry: CardEntry, commands: any SessionCommands) -> AnyView? {
        nil
    }

    /// The answer the image card sends: none.
    static func imageAnswer(for entry: CardEntry) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the image card: it takes none.
    @MainActor
    static func performImage(
        _ command: String, entry: CardEntry, state: inout CardRowState, commands: any SessionCommands
    ) -> Bool {
        false
    }
}
