import AppKit
import Testing

@testable import DesignSystem

/// The footer the chrome owns: the decline of a card that waits, the actions of the agent, the
/// buttons of its element, a button not ready yet, and an answer on its way.
@Suite struct CardFooterTests {
    private let width: CGFloat = 512
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")
    private let header = CardHeader(symbol: .shield, title: "Push the branch?")
    private let send = CardFooterButton(title: "Send", command: CardCommand.answer, style: .primary)
    private let pause = CardFooterButton(title: "Pause", command: CardCommand.act("pause"), style: .secondary)

    private func card(
        _ state: CardDisplayState, isSending: Bool = false, buttons: [CardFooterButton] = [],
        actions: [CardFooterButton] = []
    ) -> RowLayout {
        ConversationLayouts.card(
            header: header, state: state, isOpen: false, isSending: isSending, buttons: buttons, actions: actions,
            width: width, locale: english
        ) { CardBody.text("Push 4 commits to main.", width: $0) }
    }

    /// The commands of the hits of a layout, in their order.
    private func commands(_ layout: RowLayout) -> [String] {
        layout.hits.compactMap { hit in
            if case .command(let command) = hit.action { command } else { nil }
        }
    }

    /// The texts of a layout and their colors.
    private func label(_ string: String, in layout: RowLayout) throws -> (block: TextBlock, origin: CGPoint) {
        try #require(layout.texts.first { $0.block.text.string == string })
    }

    private func color(of text: (block: TextBlock, origin: CGPoint)) -> NSColor? {
        text.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    /// The color of the fill drawn in frame.
    private func fill(at frame: CGRect, in layout: RowLayout) -> NativeColor? {
        layout.items.lazy.compactMap { item -> NativeColor? in
            if case .fill(let rect, _, let color) = item, rect == frame { color } else { nil }
        }.first
    }

    @Test func aWaitingCardAlwaysHasADeclineAndAShownCardNever() throws {
        for decline in [CardDecline.refuse(locale: english), .cancel(locale: english), .dismiss(locale: english)] {
            let waiting = card(.waiting(decline: decline))
            #expect(commands(waiting) == [decline.command], "a card that waits declines, even with no button")
            #expect(waiting.texts.contains { $0.block.text.string == decline.label })
        }

        // A button of the element or an action that would decline is left out: the decline is the
        // chrome's, and only a card that waits has one.
        let forged = CardFooterButton(title: "Refuse", command: CardCommand.decline, style: .secondary)
        let asking = CardFooterButton(title: "Refuse…", command: CardCommand.declineWithReason, style: .secondary)
        let shown = card(.shown, buttons: [forged, send], actions: [asking, pause])
        #expect(commands(shown) == [CardCommand.act("pause")], "the actions of the agent alone")
        #expect(!shown.texts.contains { $0.block.text.string.hasPrefix("Refuse") })
        let waiting = card(.waiting(decline: .cancel(locale: english)), buttons: [forged, send], actions: [asking])
        #expect(commands(waiting) == [CardCommand.decline, CardCommand.answer], "one decline, the chrome's")
        #expect(waiting.texts.filter { $0.block.text.string == "Refuse" }.isEmpty)
    }

    @Test func theFooterOfAWaitingCardIsTheDeclineThenTheActionsThenTheButtons() throws {
        let layout = card(.waiting(decline: .refuse(locale: english)), buttons: [send], actions: [pause])

        #expect(commands(layout) == [CardCommand.declineWithReason, CardCommand.act("pause"), CardCommand.answer])
        let frames = layout.hits.map(\.frame)
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.maxX < $1.minX }, "from left to right")
        let end = frames.last?.maxX ?? 0
        #expect(abs(end - (width - Spacing.sm)) < 0.01, "the button the element proposes ends the line")
    }

    @Test func theDeclinesSayTheWordsOfTheApp() {
        #expect(CardDecline.refuse(locale: english).label == "Refuse…")
        #expect(CardDecline.refuse(locale: english).command == CardCommand.declineWithReason, "it asks why first")
        #expect(CardDecline.cancel(locale: english).label == "Cancel")
        #expect(CardDecline.cancel(locale: english).command == CardCommand.decline, "a cancel declines at once")
        #expect(CardDecline.dismiss(locale: english).label == "Dismiss")
        #expect(CardDecline.dismiss(locale: english).command == CardCommand.decline)
        #expect(
            [CardDecline.refuse(locale: french), .cancel(locale: french), .dismiss(locale: french)].map(\.label)
                == ["Refuser…", "Annuler", "Ignorer"])
    }

    @Test func aDisabledButtonIsGreyAndTakesNoClick() throws {
        var notYet = send
        notYet.isEnabled = false
        let layout = card(.waiting(decline: .dismiss(locale: english)), buttons: [notYet])

        #expect(commands(layout) == [CardCommand.decline], "only the decline takes a click")
        let label = try label("Send", in: layout)
        #expect(color(of: label) == NativeColor.textSecondary.nsColor)
        // Its button keeps its place, grey as a disabled push button of the Mac.
        let ready = card(.waiting(decline: .dismiss(locale: english)), buttons: [send])
        let frame = try #require(ready.hits.last?.frame)
        #expect(fill(at: frame, in: layout) == .fill)
        #expect(fill(at: frame, in: ready) == .accentFill)
        #expect(layout.height == ready.height)
        #expect(CardFooterButton(title: "Send", command: CardCommand.answer, style: .primary).isEnabled)
    }

    @Test func aCardWhoseAnswerIsOnItsWayDisablesItsFooterAndTurnsASpinner() throws {
        let still = card(.waiting(decline: .refuse(locale: english)), buttons: [send], actions: [pause])
        let sending = card(
            .waiting(decline: .refuse(locale: english)), isSending: true, buttons: [send], actions: [pause])

        #expect(sending.hits.isEmpty, "nothing to press twice")
        #expect(sending.height == still.height, "the card keeps its size")
        for title in ["Refuse…", "Pause", "Send"] {
            #expect(color(of: try label(title, in: sending)) == NativeColor.textSecondary.nsColor, "\(title)")
        }
        let spinners = sending.items.compactMap { item -> CGRect? in
            if case .spinner(let frame, _) = item { frame } else { nil }
        }
        let first = try #require(still.hits.first?.frame)
        #expect(spinners.count == 1)
        #expect(spinners.first.map { $0.maxX < first.minX && abs($0.midY - first.midY) < 0.5 } == true)
        // A card that shows sends its actions the same way.
        let shown = card(.shown, isSending: true, actions: [pause])
        #expect(shown.hits.isEmpty)
        #expect(!card(.shown, actions: [pause]).items.contains { if case .spinner = $0 { true } else { false } })
    }
}
