import Composer
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_diagram` (`DiagramCard`), mapped onto the design system: it draws its
/// fallback, hosts no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The diagram card laid out at width, in the state the reader left it in.
    static func diagram(_ entry: CardEntry, state: CardRowState, width: CGFloat, locale: Locale) -> RowLayout {
        fallback(entry, width: width)
    }

    /// The view the diagram card hosts in its slot: none.
    @MainActor
    static func diagramView(_ entry: CardEntry, commands: any SessionCommands) -> AnyView? {
        nil
    }

    /// The answer the diagram card sends: none.
    static func diagramAnswer(for entry: CardEntry) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the diagram card: it takes none.
    @MainActor
    static func performDiagram(
        _ command: String, entry: CardEntry, state: inout CardRowState, commands: any SessionCommands
    ) -> Bool {
        false
    }
}
