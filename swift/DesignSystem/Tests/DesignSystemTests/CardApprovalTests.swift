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
        details: [
            (label: "Branch", value: "main", mono: false), (label: "Commit", value: "a1b2c3d", mono: true),
        ],
        command: "make deploy ENV=production")

    private func card(_ content: ApprovalCardContent, state: CardDisplayState = .waiting) -> RowLayout {
        ConversationLayouts.card(
            header: header, state: state, isOpen: false,
            footer: ConversationLayouts.approvalFooter(content, locale: english), width: width, locale: english
        ) { ConversationLayouts.approvalBody(content, width: $0) }
    }

    private func hit(_ command: String, in layout: RowLayout) throws -> RowHit {
        try #require(layout.hits.first { $0.action == .command(command) })
    }

    private func isMono(_ text: (block: TextBlock, origin: CGPoint)?) -> Bool {
        (text?.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.isFixedPitch == true
    }

    @Test func anApprovalHasRefuseThenApprove() throws {
        let footer = ConversationLayouts.approvalFooter(content, locale: english)

        #expect(footer.decline == CardFooterButton(title: "Refuse…", command: CardCommand.decline, style: .secondary))
        #expect(footer.buttons == [CardFooterButton(title: "Approve", command: CardCommand.answer, style: .primary)])
        let layout = card(content)
        let refuse = try hit(CardCommand.decline, in: layout)
        let approve = try hit(CardCommand.answer, in: layout)
        #expect(refuse.frame.maxX < approve.frame.minX, "the decline on the left")
        #expect(refuse.label == "Refuse…" && approve.label == "Approve")
        let translated = ConversationLayouts.approvalFooter(content, locale: french)
        #expect(translated.decline?.title == "Refuser…")
        #expect(translated.buttons.map(\.title) == ["Approuver"])

        // The facts as labels and values, a value monospaced where it says so, then the command in
        // its well.
        let body = ConversationLayouts.approvalBody(content, width: 466)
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

        let bare = ConversationLayouts.approvalBody(ApprovalCardContent(details: []), width: 466)
        #expect(bare.height == 0 && bare.items.isEmpty, "nothing to show, nothing drawn")
    }

    @Test func aDestructiveApprovalUsesTheDangerButtonNamedAfterTheAction() throws {
        var destructive = content
        destructive.destructive = true
        destructive.confirmLabel = "Delete database"

        let footer = ConversationLayouts.approvalFooter(destructive, locale: english)

        #expect(footer.decline?.title == "Refuse…")
        #expect(
            footer.buttons == [
                CardFooterButton(title: "Delete database", command: CardCommand.answer, style: .danger)
            ])
        let layout = card(destructive)
        let delete = try hit(CardCommand.answer, in: layout)
        #expect(delete.label == "Delete database")
        #expect(!layout.texts.contains { $0.block.text.string == "Approve" }, "never a generic word")
        let fill = layout.items.first { item in
            if case .fill(let frame, _, _) = item { frame == delete.frame } else { false }
        }
        guard case .fill(_, _, let color) = fill else {
            Issue.record("the danger button has no fill")
            return
        }
        #expect(color == .dangerFill)
    }

    @Test func theAgentNeverLabelsTheApprovingButtonAsARefusal() {
        let refused = [
            "Cancel", "Non merci", "\u{0421}ancel", "Don't delete", "Plus tard", "Can\u{200B}cel", "Delete\u{200B}",
            "", "   ", String(repeating: "a", count: 25), "CANCEL the job", "Delete, no wait", "Not now", "Go back",
            "Décliner", "DECLINER", "Arrêter", "Ne pas supprimer", "Cancel \u{03BF}", "\u{202E}Delete",
            "Delete \u{0301}", "Delete \u{1F5D1}", "Delete \u{201C}it\u{201D}", "\u{FF23}ancel", "Delete\nit",
            // Letters that never fold to ASCII, words in another form, and the other words of refusal.
            "Clo\u{017F}e", "Dism\u{0131}ss", "St\u{00F8}p", "Annulez", "Arrêtez", "Cancelled", "Abandonner",
            "Never mind", "Quit", "Laissez tomber", "Nein", "Ferme", "Delete \u{00B5}", "Stra\u{00DF}e",
        ]
        let kept = [
            "Delete database": "Delete database", "Supprimer la base": "Supprimer la base", "  Deploy ": "Deploy",
            "Déployer": "Déployer", "Façade 2": "Façade 2",
            "Écraser le cache": "Écraser le cache", "Rebase & merge": "Rebase & merge", "Update v2.1": "Update v2.1",
            "Re-run": "Re-run", String(repeating: "a", count: 24): String(repeating: "a", count: 24),
            "Cafe\u{0301}": "Café",
        ]

        for label in refused {
            var asked = content
            asked.destructive = true
            asked.confirmLabel = label
            let footer = ConversationLayouts.approvalFooter(asked, locale: english)
            #expect(footer.buttons.map(\.title) == ["Approve"], "\(label.unicodeScalars.map(\.value))")
            #expect(footer.buttons.map(\.style) == [.danger], "the danger stays with the action")
            let translated = ConversationLayouts.approvalFooter(asked, locale: french)
            #expect(translated.buttons.map(\.title) == ["Approuver"])
        }
        for (label, shown) in kept {
            #expect(CardActionLabel.checked(label, fallback: "Approve") == shown, "\(label)")
        }
        #expect(CardActionLabel.checked(nil, fallback: "Approve") == "Approve")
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
