import AppKit
import Testing

@testable import DesignSystem

/// What VoiceOver hears of a card: the label of its row and of its buttons, in the language of the
/// locale the chrome is handed.
@Suite struct CardAccessibilityTests {
    private let width: CGFloat = 512
    private let english = Locale(identifier: "en")
    private let header = CardHeader(
        symbol: .clock, title: "Incident of December 3", tag: "18 min",
        trailing: [CardHeaderButton(symbol: .copy, command: "card/copy", label: "Copy")])
    private let footer = CardFooter(
        decline: CardFooterButton(title: "Refuse", command: CardCommand.decline, style: .secondary),
        buttons: [CardFooterButton(title: "Approve", command: CardCommand.answer, style: .primary)])

    private func card(
        _ state: CardDisplayState, isOpen: Bool = false, footer: CardFooter? = nil, locale: Locale? = nil
    ) -> RowLayout {
        ConversationLayouts.card(
            header: header, state: state, isOpen: isOpen, footer: footer, width: width, locale: locale ?? english
        ) { RowLayout(width: $0, height: 40) }
    }

    private func hit(_ command: String, in layout: RowLayout) throws -> RowHit {
        try #require(layout.hits.first { $0.action == .command(command) })
    }

    @Test func voiceOverHearsWhereACardStandsInTheLanguageOfItsLocale() throws {
        let french = Locale(identifier: "fr")

        #expect(
            card(.waiting, footer: footer).spokenText == "Incident of December 3, waiting for your answer, 18 min")
        #expect(
            card(.waiting, footer: footer, locale: french).spokenText
                == "Incident of December 3, attend ta réponse, 18 min")
        #expect(card(.shown).spokenText == "Incident of December 3, 18 min")
        let declined = CardDisplayState.declined(comment: "keep chore/deps", time: "14:35")
        #expect(card(declined, locale: french).spokenText == "Incident of December 3, refusé, keep chore/deps, 14:35")
        #expect(card(declined, isOpen: true).spokenText == "Incident of December 3, declined, keep chore/deps, 14:35")
        // The body follows the line, and the label stays with the card in the row that holds it.
        let withText = ConversationLayouts.card(
            header: header, state: .waiting, isOpen: false, footer: footer, width: width, locale: english
        ) { CardBody.text("Push 4 commits to main.", width: $0) }
        #expect(
            withText.spokenText == "Incident of December 3, waiting for your answer, 18 min\nPush 4 commits to main.")
        var row = RowLayout(width: width, height: 0)
        row.append(withText.offset(down: Spacing.l))
        #expect(row.spokenText == withText.spokenText)
    }

    @MainActor @Test func theRowOfAWaitingCardSaysItWaits() {
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: width, height: 200))
        canvas.rowLayout = card(.waiting, footer: footer)

        #expect(canvas.accessibilityLabel() == "Incident of December 3, waiting for your answer, 18 min")
        let tools = ConversationLayouts.tools(
            [
                .init(
                    id: "1", content: ToolRowContent(kind: .read, subject: "3 files read"), isOpen: false,
                    detailHeight: 0)
            ], width: width)
        canvas.rowLayout = tools
        #expect(canvas.accessibilityLabel() == "3 files read", "a row without a label reads its texts")
    }

    @Test func everyHitHasALabel() {
        let poster = RowLayout(width: width, height: 80)
        var layouts = [
            card(.shown, footer: footer), card(.waiting, footer: footer),
            CardBody.slot(entryID: "itm_1", height: 80, poster: poster, isActive: false, width: width, locale: english),
        ]
        for state in CardChromeTests.settled {
            layouts += [card(state), card(state, isOpen: true)]
        }

        for hit in layouts.flatMap(\.hits) {
            #expect(!hit.label.isEmpty, "\(hit.action)")
        }
    }

    @Test func theLineOfASettledCardSaysItsStateInTheLanguageOfItsLocale() throws {
        let state = CardDisplayState.declined(comment: "keep chore/deps", time: "14:35")

        let english = try hit(CardCommand.open, in: card(state)).label
        let french = try hit(CardCommand.open, in: card(state, locale: Locale(identifier: "fr"))).label

        #expect(english == "Incident of December 3, declined, keep chore/deps, 14:35")
        #expect(french == "Incident of December 3, refusé, keep chore/deps, 14:35")
        #expect(
            AccessibilityText.card(title: "Push?", state: .waiting, locale: Locale(identifier: "fr"))
                == "Push?, attend ta réponse")
    }
}
