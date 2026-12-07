import AppKit
import Testing

@testable import DesignSystem

/// The approval card: its facts and command, its footer, and the line it folds into once answered.
@Suite struct CardApprovalTests {
    private let width: CGFloat = 512
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")
    private let header = CardHeader(symbol: .shield, title: "Deploy to production?")
    private let content = ApprovalCardContent(
        details: [.init(label: "Branch", value: "main"), .init(label: "Commit", value: "a1b2c3d", mono: true)],
        command: "make deploy ENV=production")

    private func card(_ content: ApprovalCardContent, state: CardDisplayState = .waiting) -> RowLayout {
        ConversationLayouts.card(
            header: header, state: state, isOpen: false,
            footer: ConversationLayouts.approvalFooter(content, locale: english), width: width, locale: english
        ) { ConversationLayouts.approvalBody(content, width: $0, locale: english) }
    }

    private func hit(_ command: String, in layout: RowLayout) throws -> RowHit {
        try #require(layout.hits.first { $0.action == .command(command) })
    }

    private func isMono(_ text: (block: TextBlock, origin: CGPoint)?) -> Bool {
        (text?.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.isFixedPitch == true
    }

    @Test func anApprovalHasRefuseThenApprove() throws {
        let footer = ConversationLayouts.approvalFooter(content, locale: english)

        // The chrome's "Refuse…", which asks the user why before it declines.
        #expect(footer.decline == .refuse(locale: english))
        #expect(footer.decline?.asksReason == true && footer.decline?.command == CardCommand.declineWithReason)
        #expect(footer.buttons == [CardFooterButton(title: "Approve", command: CardCommand.answer, style: .primary)])
        let layout = card(content)
        let refuse = try hit(CardCommand.declineWithReason, in: layout)
        let approve = try hit(CardCommand.answer, in: layout)
        #expect(refuse.frame.maxX < approve.frame.minX, "the decline on the left")
        #expect(refuse.label == "Refuse…" && approve.label == "Approve")
        let translated = ConversationLayouts.approvalFooter(content, locale: french)
        #expect(translated.decline?.label == "Refuser…")
        #expect(translated.buttons.map(\.title) == ["Approuver"])

        // The facts as labels and values, a value monospaced where it says so, then the command in
        // its well.
        let body = ConversationLayouts.approvalBody(content, width: 466, locale: english)
        let texts = body.texts
        let strings = texts.map(\.block.text.string)
        #expect(strings == ["Branch", "main", "Commit", "a1b2c3d", "make deploy ENV=production"])
        #expect(!isMono(texts[1]) && isMono(texts[3]) && isMono(texts[4]))
        let wells: [(CGRect, NativeColor)] = body.items.compactMap { item in
            if case .fill(let frame, _, let color) = item { (frame, color) } else { nil }
        }
        #expect(wells.map(\.1) == [.fill], "one well, around the command")
        #expect(wells.first.map { $0.0.minY > texts[3].origin.y } == true)
        #expect(body.height == wells.first?.0.maxY)

        let bare = ConversationLayouts.approvalBody(ApprovalCardContent(details: []), width: 466, locale: english)
        #expect(bare.height == 0 && bare.items.isEmpty, "nothing to show, nothing drawn")
        // Two cards that say the same are the same, as the conversation compares them.
        #expect(content == ApprovalCardContent(details: content.details, command: content.command))
        #expect(ApprovalCardContent.Detail(label: "Branch", value: "main").mono == false, "proportional by default")
    }

    @Test func aDestructiveApprovalUsesTheDangerButtonNamedAfterTheAction() throws {
        var destructive = content
        destructive.destructive = true
        destructive.verb = .delete

        let footer = ConversationLayouts.approvalFooter(destructive, locale: english)

        #expect(footer.decline == .refuse(locale: english))
        #expect(footer.buttons == [CardFooterButton(title: "Delete", command: CardCommand.answer, style: .danger)])
        let layout = card(destructive)
        let delete = try hit(CardCommand.answer, in: layout)
        #expect(delete.label == "Delete")
        #expect(!layout.texts.contains { $0.block.text.string == "Approve" }, "named after the action")
        let fill = layout.items.first { item in
            if case .fill(let frame, _, _) = item { frame == delete.frame } else { false }
        }
        guard case .fill(_, _, let color) = fill else {
            Issue.record("the danger button has no fill")
            return
        }
        #expect(color == .dangerFill)
        // The danger goes with the action, whatever its verb.
        destructive.destructive = false
        #expect(ConversationLayouts.approvalFooter(destructive, locale: english).buttons.map(\.style) == [.primary])
    }

    @Test func everyVerbHasAnEnglishAndAFrenchString() {
        let expected: [ApprovalVerb: (english: String, french: String)] = [
            .approve: ("Approve", "Approuver"), .delete: ("Delete", "Supprimer"), .deploy: ("Deploy", "Déployer"),
            .publish: ("Publish", "Publier"), .release: ("Release", "Livrer"), .push: ("Push", "Pousser"),
            .forcePush: ("Force push", "Pousser de force"), .merge: ("Merge", "Fusionner"), .run: ("Run", "Exécuter"),
            .send: ("Send", "Envoyer"), .overwrite: ("Overwrite", "Écraser"), .reset: ("Reset", "Réinitialiser"),
            .restart: ("Restart", "Redémarrer"), .install: ("Install", "Installer"), .migrate: ("Migrate", "Migrer"),
            .remove: ("Remove", "Retirer"),
        ]

        #expect(Set(expected.keys) == Set(ApprovalVerb.allCases), "every verb, and only them")
        for verb in ApprovalVerb.allCases {
            #expect(verb.title(locale: english) == expected[verb]?.english, "\(verb)")
            #expect(verb.title(locale: french) == expected[verb]?.french, "\(verb)")
        }
        // The button says the verb of the card, in the language of the reader.
        let deploy = ApprovalCardContent(details: [], verb: .deploy)
        #expect(ConversationLayouts.approvalFooter(deploy, locale: french).buttons.map(\.title) == ["Déployer"])
        #expect(ApprovalCardContent(details: []).verb == .approve, "Approve unless the card names its action")
    }

    @Test func anAnsweredApprovalSaysApproved() throws {
        #expect(ConversationLayouts.approvalSummary(locale: english) == "Approved")
        #expect(ConversationLayouts.approvalSummary(locale: french) == "Approuvé")

        let summary = ConversationLayouts.approvalSummary(locale: english)
        let answered = card(content, state: .answered(summary: summary, time: "14:02"))

        #expect(answered.height == ConversationLayouts.cardHeaderHeight, "folded into one line")
        #expect(answered.texts.map(\.block.text.string) == ["Deploy to production?", "· Approved", "14:02"])
        #expect(answered.hits.map(\.action) == [.command(CardCommand.open)], "no button left to press")

        // Declined, the line says the reason the user gave.
        let declined = card(content, state: .declined(comment: "Not now, wait for QA", time: "14:05"))
        let line = declined.texts.map(\.block.text.string)
        #expect(line == ["Deploy to production?", "· Not now, wait for QA", "14:05"])
    }
}
