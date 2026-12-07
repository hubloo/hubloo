import AppKit
import Testing

@testable import DesignSystem

/// The chrome every card stands on: its group, its header, its states, its footer and the slot of a
/// hosted body.
@Suite struct CardChromeTests {
    private let width: CGFloat = 512
    private let english = Locale(identifier: "en")
    private let header = CardHeader(
        symbol: .clock, title: "Incident of December 3", tag: "18 min",
        trailing: [CardHeaderButton(symbol: .copy, command: "card/copy", label: "Copy")])
    private let approve = [CardFooterButton(title: "Approve", command: CardCommand.answer, style: .primary)]
    /// A button the agent put on the card.
    static let pause = CardFooterButton(title: "Pause", command: CardCommand.act("pause"), style: .secondary)
    /// A card that waits, declined at once.
    private var waiting: CardDisplayState { .waiting(decline: .cancel(locale: english)) }

    static let settled: [CardDisplayState] = [
        .answered(summary: "Approved", time: "14:32"), .declined(comment: "keep chore/deps", time: "14:35"),
        .cancelled(time: "14:40"), .lost(time: "14:41"),
    ]

    /// A body of a height, one fill across its width, so a test finds where the chrome put it.
    private func body(height: CGFloat) -> (CGFloat) -> RowLayout {
        { width in
            RowLayout(
                width: width, height: height,
                items: [.fill(CGRect(x: 0, y: 0, width: width, height: height), radius: 0, color: .surfaceWell)])
        }
    }

    private func card(
        _ state: CardDisplayState, isOpen: Bool = false, isSending: Bool = false, buttons: [CardFooterButton] = [],
        actions: [CardFooterButton] = [], locale: Locale? = nil
    ) -> RowLayout {
        ConversationLayouts.card(
            header: header, state: state, isOpen: isOpen, isSending: isSending, buttons: buttons, actions: actions,
            width: width, locale: locale ?? english, body: body(height: 40))
    }

    private func hits(_ layout: RowLayout) -> [String] {
        layout.hits.compactMap { hit in
            if case .command(let command) = hit.action { command } else { nil }
        }
    }

    /// A filled rectangle a layout draws.
    private struct Fill {
        let frame: CGRect
        let radius: CGFloat
        let color: NativeColor
    }

    private func fills(_ layout: RowLayout) -> [Fill] {
        layout.items.compactMap { item in
            if case .fill(let frame, let radius, let color) = item {
                Fill(frame: frame, radius: radius, color: color)
            } else {
                nil
            }
        }
    }

    private func symbols(_ layout: RowLayout) -> [(symbol: Symbol, color: NativeColor)] {
        layout.items.compactMap { item in
            if case .symbol(let symbol, _, _, let color, _) = item { (symbol, color) } else { nil }
        }
    }

    private func texts(_ layout: RowLayout) -> [String] {
        layout.texts.map(\.block.text.string)
    }

    private func hit(_ command: String, in layout: RowLayout) throws -> RowHit {
        try #require(layout.hits.first { $0.action == .command(command) })
    }

    private func symbolFrames(_ layout: RowLayout) -> [CGRect] {
        layout.items.compactMap { item in
            if case .symbol(_, let frame, _, _, _) = item { frame } else { nil }
        }
    }

    private func color(of text: (block: TextBlock, origin: CGPoint)?) -> NSColor? {
        text?.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    @Test func aShownCardIsOneGroupWithItsBodyUnderItsTitle() throws {
        let layout = card(.shown)

        guard case .fill(let group, let radius, let color) = layout.items.first else {
            Issue.record("the group is not the first item")
            return
        }
        #expect(group == CGRect(x: 0, y: 0, width: width, height: layout.height))
        #expect(radius == Radius.card)
        #expect(color == .surfaceSecondary)
        #expect(fills(layout).filter { $0.color == .surfaceSecondary }.count == 1, "one surface, nothing nested")
        let bodyFill = try #require(fills(layout).first { $0.color == .surfaceWell })
        #expect(bodyFill.frame.minX == ConversationLayouts.cardBodyLeft)
        #expect(bodyFill.frame.width == ConversationLayouts.cardBodyWidth(width))
        #expect(bodyFill.frame.maxX == width - Spacing.sm)
        #expect(bodyFill.frame.minY == Spacing.xs + ConversationLayouts.cardHeaderHeight)
        #expect(layout.height == bodyFill.frame.maxY + Spacing.sm)
        #expect(layout.texts.first?.origin.x == bodyFill.frame.minX, "the body starts under the title")
        let button = try hit("card/copy", in: layout)
        #expect(button.frame.minY >= Spacing.xs && button.frame.maxY <= bodyFill.frame.minY)
        #expect(button.frame.maxX <= width - Spacing.xs)
        #expect(button.label == "Copy")
        #expect(button.hoverFill == .fill)
        #expect(symbols(layout).contains { $0.symbol == .clock && $0.color == .textSecondary })
        #expect(texts(layout) == ["Incident of December 3", "· 18 min"])
    }

    @Test func aWaitingCardIsToldByItsButtonsAlone() throws {
        let layout = card(waiting, buttons: approve)
        let shown = card(.shown)

        #expect(fills(layout).first?.color == .surfaceSecondary, "the group of a card that shows")
        let strokes = layout.items.filter { item in
            if case .stroke = item { true } else { false }
        }
        #expect(strokes.isEmpty)
        // Its symbol is grey as the icons of the tools, as on a card that shows.
        #expect(symbols(layout).map(\.color) == [.textSecondary, .textSecondary])
        #expect(symbols(layout).map(\.color) == symbols(shown).map(\.color))
        // The accent is the default button's alone.
        let approve = try hit(CardCommand.answer, in: layout)
        #expect(fills(layout).filter { $0.color == .accentFill }.map(\.frame) == [approve.frame])
        #expect(!symbols(layout).contains { $0.color == .accent || $0.color == .accentText })
        // No word says it waits: the texts are the card's own and its buttons.
        #expect(Set(texts(layout)) == ["Incident of December 3", "· 18 min", "Cancel", "Approve"])
    }

    @Test(arguments: settled)
    func anAnsweredCardCollapsesToOneLineOfTools(state: CardDisplayState) throws {
        let layout = card(state, buttons: approve, actions: [Self.pause])

        #expect(layout.height == ConversationLayouts.cardHeaderHeight)
        #expect(fills(layout).isEmpty, "no group nor pill: a line of the conversation")
        #expect(layout.hits.count == 1)
        let open = try hit(CardCommand.open, in: layout)
        #expect(open.frame == CGRect(x: 0, y: 0, width: width, height: layout.height))
        #expect(open.isExpanded == false)
        #expect(open.hoverFill == .fill, "it lights up as a line of tools")
        #expect(texts(layout).first == "Incident of December 3")
        #expect(color(of: layout.texts.first) == NativeColor.textSecondary.nsColor)
        let (symbol, tint): (Symbol, NativeColor) =
            switch state {
            case .answered: (.done, .success)
            case .declined: (.failed, .danger)
            case .cancelled: (.cancelled, .textSecondary)
            default: (.remove, .textSecondary)
            }
        #expect(symbols(layout).map(\.symbol) == [.clock, symbol])
        #expect(symbols(layout).map(\.color) == [.textSecondary, tint])
        let title = try #require(layout.texts.first)
        let outcome = try #require(symbolFrames(layout).last)
        #expect(outcome.minX > title.origin.x + title.block.size.width, "the state follows the answer")

        // Opened, the line heads the whole card again, without its footer: the question is settled.
        let opened = card(state, isOpen: true, buttons: approve, actions: [Self.pause])
        #expect(fills(opened).first?.color == .surfaceSecondary)
        #expect(fills(opened).contains { $0.color == .surfaceWell })
        #expect(try hit(CardCommand.open, in: opened).isExpanded == true)
        #expect(hits(opened) == [CardCommand.open, "card/copy"], "no footer: the question is settled")
    }

    @Test func aSettledLineSaysTheAnswerAndItsTime() {
        let answered = card(.answered(summary: "Approved", time: "14:32"))
        let declined = card(.declined(comment: nil, time: "14:35"))

        #expect(texts(answered) == ["Incident of December 3", "· Approved", "14:32"])
        #expect(answered.texts.allSatisfy { color(of: $0) == NativeColor.textSecondary.nsColor })
        let time = answered.texts.last
        #expect(abs((time.map { $0.origin.x + $0.block.size.width } ?? 0) - (width - Spacing.sm)) < 1)
        #expect(texts(declined) == ["Incident of December 3", "14:35"])
    }

    @Test func aCardLinesUpWithTheLinesOfTools() throws {
        let tools = ConversationLayouts.tools(
            [
                .init(
                    id: "1", content: ToolRowContent(kind: .read, subject: "3 files read"), isOpen: false,
                    detailHeight: 0)
            ], width: width)
        let toolIcon = try #require(symbolFrames(tools).first)
        let toolLabel = try #require(tools.texts.first)

        for layout in [card(.answered(summary: "Approved", time: "14:32")), card(.shown)] {
            let icon = try #require(symbolFrames(layout).first)
            #expect(icon.minX == toolIcon.minX)
            #expect(icon.size == toolIcon.size)
            #expect(layout.texts.first?.origin.x == toolLabel.origin.x)
        }
    }

    @Test func theDeclineButtonIsLeftOfTheKindsButtons() throws {
        let layout = card(waiting, buttons: approve)

        let decline = try hit(CardCommand.decline, in: layout)
        let approve = try hit(CardCommand.answer, in: layout)
        #expect(decline.frame.maxX < approve.frame.minX)
        #expect(decline.frame.midY == approve.frame.midY)
        #expect(approve.frame.maxX == width - Spacing.sm, "the buttons end at the end of the card")
        #expect(approve.frame.maxY == layout.height - Spacing.sm)
        let bodyFill = try #require(fills(layout).first { $0.color == .surfaceWell })
        #expect(decline.frame.minY > bodyFill.frame.maxY)
        let approveFill = try #require(fills(layout).first { $0.frame == approve.frame })
        let declineFill = try #require(fills(layout).first { $0.frame == decline.frame })
        #expect(approveFill.color == .accentFill)
        #expect(declineFill.color == .fill)
        // Push buttons, as a sheet draws them: rounded rectangles, never capsules.
        #expect(approveFill.radius == Radius.tight)
        #expect(approveFill.radius < approve.frame.height / 2)
    }

    @Test func aDeclineThatAsksAReasonRunsTheCommandThatAsksIt() throws {
        let layout = card(.waiting(decline: .refuse(locale: english)))

        let refuse = try hit(CardCommand.declineWithReason, in: layout)
        #expect(refuse.label == "Refuse…")
        #expect(!layout.hits.contains { $0.action == .command(CardCommand.decline) })
        #expect(fills(layout).contains { $0.frame == refuse.frame && $0.color == .fill }, "grey, as every decline")
        let french = card(.waiting(decline: .refuse(locale: Locale(identifier: "fr"))))
        #expect(texts(french).contains("Refuser…"))
    }

    @Test func aDangerButtonIsFilledRed() throws {
        let danger = [CardFooterButton(title: "Delete", command: CardCommand.answer, style: .danger)]
        let layout = card(waiting, buttons: danger)

        let delete = try hit(CardCommand.answer, in: layout)
        #expect(fills(layout).contains { $0.frame == delete.frame && $0.color == .dangerFill })
    }

    @Test func anEmptyFooterDrawsNothing() {
        let bare = card(.shown)
        // A card that shows draws no button of its element: they answer a question it does not ask.
        let empty = card(.shown, buttons: approve)

        #expect(empty.height == bare.height)
        #expect(empty.hits.count == bare.hits.count)
    }

    @Test func aHeaderHoldsThreeButtonsAtMost() {
        let buttons = (0..<5).map { CardHeaderButton(symbol: .copy, command: "card/b\($0)", label: "B\($0)") }
        let layout = ConversationLayouts.card(
            header: CardHeader(symbol: .card, title: "Title", trailing: buttons), state: .shown, isOpen: false,
            isSending: false, buttons: [], actions: [], width: width, locale: english, body: body(height: 0))

        #expect(layout.hits.map(\.action) == (0..<3).map { .command("card/b\($0)") })
        #expect(layout.height == Spacing.xs + ConversationLayouts.cardHeaderHeight + Spacing.sm)
    }

    @Test func aHeaderButtonThatCannotActIsFaintAndTakesNoClick() {
        let copy = CardHeaderButton(symbol: .copy, command: "card/copy", label: "Copy")
        let back = CardHeaderButton(symbol: .chevronLeft, command: "card/back", label: "Back")
        var notYet = back
        notYet.isEnabled = false
        func layout(_ buttons: [CardHeaderButton]) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(symbol: .card, title: "Title", trailing: buttons), state: .shown, isOpen: false,
                isSending: false, buttons: [], actions: [], width: width, locale: english, body: body(height: 0))
        }

        let disabled = layout([notYet, copy])
        let enabled = layout([back, copy])

        #expect(hits(disabled) == ["card/copy"], "VoiceOver offers it no more than a click")
        #expect(hits(enabled) == ["card/back", "card/copy"])
        #expect(symbols(disabled).first { $0.symbol == .chevronLeft }?.color == .strongFill)
        #expect(symbols(enabled).first { $0.symbol == .chevronLeft }?.color == .textSecondary)
        #expect(symbols(disabled).first { $0.symbol == .copy }?.color == .textSecondary)
        #expect(symbolFrames(disabled) == symbolFrames(enabled), "it keeps its place")
        #expect(copy.isEnabled)
    }

    @Test func theFallbackCardShowsItsText() {
        let header = CardHeader(symbol: .card, title: "A card of a newer service")
        let layout = ConversationLayouts.fallbackCard(
            header: header, text: "Three events, the last one failed.", width: width)

        #expect(texts(layout) == ["A card of a newer service", "Three events, the last one failed."])
        #expect(fills(layout).map(\.color) == [.surfaceSecondary], "the text stands on the group, in no well")
        #expect(layout.texts.last?.origin.x == ConversationLayouts.cardBodyLeft)
        // Without a text it still shows its title: never nothing.
        let bare = ConversationLayouts.fallbackCard(header: header, text: " \n", width: width)
        #expect(texts(bare) == ["A card of a newer service"])
        #expect(bare.height == Spacing.xs + ConversationLayouts.cardHeaderHeight + Spacing.sm)
    }

    @Test func aCardOfAnyStateTakesTheTextOfItsFallback() throws {
        let state = CardDisplayState.declined(comment: "not now", time: "14:35")

        let layout = ConversationLayouts.card(
            header: header, state: state, isOpen: true, isSending: false, buttons: approve, actions: [], width: width,
            locale: english
        ) { CardBody.text("Three events, the last one failed.", width: $0) }

        #expect(texts(layout).last == "Three events, the last one failed.")
        #expect(layout.texts.last?.origin.x == ConversationLayouts.cardBodyLeft)
        #expect(symbols(layout).contains { $0.symbol == .failed && $0.color == .danger })
    }
}
