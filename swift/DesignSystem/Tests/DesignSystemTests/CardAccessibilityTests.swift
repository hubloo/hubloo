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
    private let approve = [CardFooterButton(title: "Approve", command: CardCommand.answer, style: .primary)]
    private var waiting: CardDisplayState { .waiting(decline: .refuse(locale: english)) }

    private func card(
        _ state: CardDisplayState, isOpen: Bool = false, buttons: [CardFooterButton] = [], locale: Locale? = nil
    ) -> RowLayout {
        ConversationLayouts.card(
            header: header, state: state, isOpen: isOpen, isSending: false, buttons: buttons, actions: [],
            width: width, locale: locale ?? english
        ) { RowLayout(width: $0, height: 40) }
    }

    private func hit(_ command: String, in layout: RowLayout) throws -> RowHit {
        try #require(layout.hits.first { $0.action == .command(command) })
    }

    @Test func voiceOverHearsWhereACardStandsInTheLanguageOfItsLocale() throws {
        let french = Locale(identifier: "fr")

        #expect(
            card(waiting, buttons: approve).spokenText == "Incident of December 3, waiting for your answer, 18 min")
        #expect(
            card(waiting, buttons: approve, locale: french).spokenText
                == "Incident of December 3, attend ta réponse, 18 min")
        #expect(card(.shown).spokenText == "Incident of December 3, 18 min")
        let declined = CardDisplayState.declined(comment: "keep chore/deps", time: "14:35")
        #expect(card(declined, locale: french).spokenText == "Incident of December 3, refusé, keep chore/deps, 14:35")
        #expect(card(declined, isOpen: true).spokenText == "Incident of December 3, declined, keep chore/deps, 14:35")
        // The body follows the line, and the label stays with the card in the row that holds it.
        let withText = ConversationLayouts.card(
            header: header, state: waiting, isOpen: false, isSending: false, buttons: approve, actions: [],
            width: width, locale: english
        ) { CardBody.text("Push 4 commits to main.", width: $0) }
        #expect(
            withText.spokenText == "Incident of December 3, waiting for your answer, 18 min\nPush 4 commits to main.")
        var row = RowLayout(width: width, height: 0)
        row.append(withText.offset(down: Spacing.l))
        #expect(row.spokenText == withText.spokenText)
    }

    @MainActor @Test func theRowOfAWaitingCardSaysItWaits() {
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: width, height: 200))
        canvas.rowLayout = card(waiting, buttons: approve)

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
        let pause = CardFooterButton(title: "Pause", command: CardCommand.act("pause"), style: .secondary)
        var layouts = [
            card(.shown, buttons: approve), card(waiting, buttons: approve),
            ConversationLayouts.card(
                header: header, state: waiting, isOpen: false, isSending: false, buttons: approve, actions: [pause],
                width: width, locale: english
            ) { CardBody.buttons([pause], width: $0) },
            CardBody.slot(
                entryID: "itm_1", height: 80, poster: poster, isActive: false, activateLabel: "Play", width: width),
            CardBody.fold(
                shown: 8, total: 20, unit: .rows, isOpen: false, command: "card/fold", width: width, locale: english),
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
            AccessibilityText.card(title: "Push?", state: waiting, locale: Locale(identifier: "fr"))
                == "Push?, attend ta réponse")
    }

    @MainActor @Test func theViewHostedInARowIsAmongItsElements() throws {
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: width, height: 200))
        let poster = RowLayout(width: width, height: 80)
        canvas.rowLayout = ConversationLayouts.card(
            header: header, state: waiting, isOpen: false, isSending: false, buttons: approve, actions: [],
            width: width, locale: english
        ) {
            CardBody.slot(
                entryID: "itm_1", height: 80, poster: poster, isActive: true, activateLabel: "Fill in", width: $0)
        }
        let slot = try #require(canvas.rowLayout.slots.first)
        // The view of the form, as the chat hosts it in the slot of the card.
        let form = HostedForm(frame: slot.frame)
        canvas.addSubview(form)

        let children = try #require(canvas.accessibilityChildren())

        // The buttons of the row first, then the view its slot holds.
        #expect(children.last as? HostedForm === form)
        #expect(children.compactMap { $0 as? RowAccessibilityButton }.count == canvas.rowLayout.hits.count)
        #expect(!children.contains { $0 is RowBand }, "the bands are drawings, not elements")
    }

    @MainActor @Test func aButtonThatCannotActIsReadDimmedInItsPlaceAndPressesNothing() throws {
        let arrows = CardHeader(
            symbol: .clock, title: "Tour", tag: "",
            trailing: [
                CardHeaderButton(symbol: .chevronLeft, command: "tour/previous", label: "Previous", isEnabled: false),
                CardHeaderButton(symbol: .chevronRight, command: "tour/next", label: "Next"),
            ])
        let send = CardFooterButton(title: "Send", command: CardCommand.answer, style: .primary, isEnabled: false)
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: width, height: 200))
        var pressed: [RowAction] = []
        canvas.onAction = { pressed.append($0) }
        canvas.rowLayout = ConversationLayouts.card(
            header: arrows, state: waiting, isOpen: false, isSending: false, buttons: [send], actions: [],
            width: width, locale: english
        ) { RowLayout(width: $0, height: 40) }

        let buttons = try #require(canvas.accessibilityChildren()).compactMap { $0 as? RowAccessibilityButton }

        #expect(buttons.map { $0.accessibilityLabel() ?? "" } == ["Previous", "Next", "Refuse…", "Send"])
        #expect(buttons.map { $0.isAccessibilityEnabled() } == [false, true, true, false])
        #expect(canvas.rowLayout.hits.map(\.label) == ["Next", "Refuse…"], "no click reaches what cannot act")
        #expect(!buttons[0].accessibilityPerformPress() && !buttons[3].accessibilityPerformPress())
        #expect(pressed.isEmpty)
        #expect(buttons[1].accessibilityPerformPress())
        #expect(pressed == [.command("tour/next")])

        // While the answer goes, every button of the footer is read dimmed.
        canvas.rowLayout = ConversationLayouts.card(
            header: header, state: waiting, isOpen: false, isSending: true, buttons: approve, actions: [],
            width: width, locale: english
        ) { RowLayout(width: $0, height: 40) }
        let sending = try #require(canvas.accessibilityChildren()).compactMap { $0 as? RowAccessibilityButton }
        #expect(sending.map { $0.accessibilityLabel() ?? "" } == ["Copy", "Refuse…", "Approve"])
        #expect(sending.map { $0.isAccessibilityEnabled() } == [true, false, false])
    }
}

/// HostedForm stands for a view a card hosts, an element of VoiceOver of its own.
private final class HostedForm: NSView {
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
}
