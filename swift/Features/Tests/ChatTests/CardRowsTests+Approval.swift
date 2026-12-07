import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The approval card, a reference element: its facts, its command and its verb mapped onto the
/// approval of the design system, and how it is answered and refused.
extension CardRowsTests {
    /// A card of `request_approval` that deletes a database, waiting for the user.
    static let deletion = Hubloo_V1_Card.with {
        $0.cardID = "crd_4"
        $0.toolName = "request_approval"
        $0.title = "Delete the staging database?"
        $0.fallbackText = "Delete the database staging: dropdb --if-exists staging"
        $0.symbol = "exclamationmark.triangle"
        $0.state = .waiting
        $0.approval = .with {
            $0.action = "Delete the staging database"
            $0.details = [
                .with {
                    $0.label = "Database"
                    $0.value = "staging"
                    $0.mono = true
                },
                .with {
                    $0.label = "Size"
                    $0.value = "4.2 GB"
                },
            ]
            $0.command = "dropdb --if-exists staging"
            $0.destructive = true
            $0.verb = .delete
        }
    }

    @Test func anApprovalMapsItsFactsItsCommandAndItsVerb() {
        let content = CardRows.approvalContent(Self.deletion.approval)

        #expect(
            content
                == ApprovalCardContent(
                    details: [
                        .init(label: "Database", value: "staging", mono: true), .init(label: "Size", value: "4.2 GB"),
                    ], command: "dropdb --if-exists staging", destructive: true, verb: .delete))
        #expect(CardRows.approvalContent(Self.approval.approval) == ApprovalCardContent(details: []), "no command")

        let verbs: [(Hubloo_V1_ApprovalVerb, ApprovalVerb)] = [
            (.unspecified, .approve), (.delete, .delete), (.deploy, .deploy), (.publish, .publish),
            (.release, .release), (.push, .push), (.forcePush, .forcePush), (.merge, .merge), (.run, .run),
            (.send, .send), (.overwrite, .overwrite), (.reset, .reset), (.restart, .restart), (.install, .install),
            (.migrate, .migrate), (.remove, .remove), (.UNRECOGNIZED(99), .approve),
        ]
        #expect(Set(verbs.map(\.1)) == Set(ApprovalVerb.allCases), "every verb of the app is reached")
        #expect(Set(verbs.map(\.0)).isSuperset(of: Hubloo_V1_ApprovalVerb.allCases), "every verb of the service")
        for (sent, drawn) in verbs {
            #expect(CardRows.approvalVerb(sent) == drawn, "\(sent)")
        }
    }

    @Test func anApprovalApprovesWithItsVerbAndRefuseAsksWhy() async throws {
        let laid = cardLayout(Self.deletion)

        #expect(texts(laid).contains("dropdb --if-exists staging") && texts(laid).contains("4.2 GB"))
        #expect(!texts(laid).contains(Self.deletion.fallbackText), "its facts, not its fallback")
        let delete = try #require(hit(CardCommand.answer, in: laid))
        let refuse = try #require(hit(CardCommand.declineWithReason, in: laid))
        #expect(delete.label == "Delete" && refuse.label == "Refuse…")
        #expect(hit(CardCommand.decline, in: laid) == nil, "a refusal always asks why")

        let (model, _) = model()
        let entry = Self.entry(Self.deletion)
        await model.perform(card: CardCommand.answer, on: entry)
        #expect(
            commands.cards == [.answer(cardID: "crd_4", answer: .with { $0.approval = Hubloo_V1_ApprovalAnswer() })])
        await model.perform(card: CardCommand.declineWithReason, on: entry)
        #expect(model.pendingDecline == PendingCardDecline(entry: entry), "the chat asks why first")
        #expect(commands.cards.count == 1, "nothing declined before the user says why")
    }

    @Test func aSettledApprovalSaysApprovedOrTheReasonOfItsRefusal() {
        var approved = Self.deletion
        approved.state = .answered
        approved.answer = .with { $0.approval = Hubloo_V1_ApprovalAnswer() }
        var refused = Self.deletion
        refused.state = .declined
        refused.answer = .with { $0.comment = "QA still uses it" }

        let line = cardLayout(approved)
        let declined = cardLayout(refused)

        #expect(line.height == ConversationLayouts.cardHeaderHeight, "folded into its line")
        #expect(texts(line).contains("· Approved"))
        #expect(texts(declined).contains("· QA still uses it"))
        #expect(hit(CardCommand.answer, in: line) == nil && hit(CardCommand.declineWithReason, in: line) == nil)
        let opened = cardLayout(approved, state: CardRowState(isOpen: true))
        #expect(texts(opened).contains("dropdb --if-exists staging"), "opened, it shows what was approved")
    }
}
