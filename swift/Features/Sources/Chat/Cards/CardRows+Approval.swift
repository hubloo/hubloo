import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `request_approval` (`ApprovalCard`), mapped onto the design system: its facts and
/// its command, then, while it waits, the chrome's "Refuse…", which asks why, and the button that
/// approves, which says the verb of the card, red when the action cannot be undone. Answered, its
/// line says "Approved"; declined, the reason the user gave. It hosts no view and takes no command
/// of its own; answering it approves the action.
extension CardRows {
    /// The approval card laid out at width, in the state the reader left it in.
    static func approval(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        let content = approvalContent(entry.card.approval)
        return ConversationLayouts.card(
            header: header(entry, default: .shield),
            state: displayState(entry, summary: ConversationLayouts.approvalSummary(locale: locale), locale: locale),
            isOpen: state.isOpen, isSending: state.isSending,
            buttons: ConversationLayouts.approvalButtons(content, locale: locale), actions: actionButtons(entry),
            width: width, locale: locale
        ) { ConversationLayouts.approvalBody(content, width: $0, locale: locale) }
    }

    /// The facts, the command and the button of an approval as the design system draws them.
    static func approvalContent(_ approval: Hubloo_V1_ApprovalCard) -> ApprovalCardContent {
        ApprovalCardContent(
            details: approval.details.map {
                ApprovalCardContent.Detail(label: $0.label, value: $0.value, mono: $0.mono)
            },
            command: approval.command.isEmpty ? nil : approval.command, destructive: approval.destructive,
            verb: approvalVerb(approval.verb))
    }

    // One case per verb: the switch grows with them, and stays exhaustive.
    // swiftlint:disable cyclomatic_complexity
    /// The verb the button that approves says; "Approve" for none or for a verb this app does not
    /// know, as a newer service may send.
    static func approvalVerb(_ verb: Hubloo_V1_ApprovalVerb) -> ApprovalVerb {
        switch verb {
        case .delete: .delete
        case .deploy: .deploy
        case .publish: .publish
        case .release: .release
        case .push: .push
        case .forcePush: .forcePush
        case .merge: .merge
        case .run: .run
        case .send: .send
        case .overwrite: .overwrite
        case .reset: .reset
        case .restart: .restart
        case .install: .install
        case .migrate: .migrate
        case .remove: .remove
        case .unspecified, .UNRECOGNIZED: .approve
        }
    }
    // swiftlint:enable cyclomatic_complexity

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
