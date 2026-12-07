import Composer
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `request_approval` (`ApprovalCard`), mapped onto the design system: it draws its
/// fallback, hosts no view and takes no command of its own; answering it approves the action.
extension CardRows {
    /// The approval card laid out at width, in the state the reader left it in.
    static func approval(_ entry: CardEntry, state: CardRowState, width: CGFloat, locale: Locale) -> RowLayout {
        fallback(entry, width: width)
    }

    /// The view the approval card hosts in its slot: none.
    @MainActor
    static func approvalView(_ entry: CardEntry, commands: any SessionCommands) -> AnyView? {
        nil
    }

    /// The answer the approval card sends: the approval itself, which carries nothing more; a
    /// refusal is a decline.
    static func approvalAnswer(for entry: CardEntry) -> Hubloo_V1_CardAnswer? {
        .with { $0.approval = Hubloo_V1_ApprovalAnswer() }
    }

    /// Runs a command of the approval card: it takes none.
    @MainActor
    static func performApproval(
        _ command: String, entry: CardEntry, state: inout CardRowState, commands: any SessionCommands
    ) -> Bool {
        false
    }
}
