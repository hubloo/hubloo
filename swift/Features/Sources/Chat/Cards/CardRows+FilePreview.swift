import Composer
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `preview_file` (`FilePreviewCard`), mapped onto the design system: it draws its
/// fallback, hosts no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The file preview card laid out at width, in the state the reader left it in.
    static func filePreview(_ entry: CardEntry, state: CardRowState, width: CGFloat, locale: Locale) -> RowLayout {
        fallback(entry, width: width)
    }

    /// The view the file preview card hosts in its slot: none.
    @MainActor
    static func filePreviewView(_ entry: CardEntry, commands: any SessionCommands) -> AnyView? {
        nil
    }

    /// The answer the file preview card sends: none.
    static func filePreviewAnswer(for entry: CardEntry) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the file preview card: it takes none.
    @MainActor
    static func performFilePreview(
        _ command: String, entry: CardEntry, state: inout CardRowState, commands: any SessionCommands
    ) -> Bool {
        false
    }
}
