import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `request_approval` (`ApprovalCard`), mapped onto the design system: it draws its
/// fallback, its decline "Refuse…" asking why, hosts no view and takes no command of its own;
/// answering it approves the action.
extension CardRows {
    /// The approval card laid out at width, in the state the reader left it in.
    static func approval(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        fallback(entry, state: state, width: width, locale: locale, decline: .refuse(locale: locale))
    }

    /// The view the approval card hosts in its slot: none.
    @MainActor
    static func approvalView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the approval card sends: the approval itself, which carries nothing more; a
    /// refusal is a decline.
    static func approvalAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        .with { $0.approval = Hubloo_V1_ApprovalAnswer() }
    }

    /// Runs a command of the approval card: it takes none.
    @MainActor
    static func performApproval(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        false
    }
}
