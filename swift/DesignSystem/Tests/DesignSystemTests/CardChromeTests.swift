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
    private let footer = CardFooter(
        decline: CardFooterButton(title: "Refuse", command: CardCommand.decline, style: .secondary),
        buttons: [CardFooterButton(title: "Approve", command: CardCommand.answer, style: .primary)])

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
        _ state: CardDisplayState, isOpen: Bool = false, footer: CardFooter? = nil, locale: Locale? = nil
    ) -> RowLayout {
        ConversationLayouts.card(
            header: header, state: state, isOpen: isOpen, footer: footer, width: width, locale: locale ?? english,
            body: body(height: 40))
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

    @Test func aShownCardHasGroupHeaderAndBody() throws {
        let layout = card(.shown)

        guard case .fill(let group, let radius, let color) = layout.items.first else {
            Issue.record("the group is not the first item")
            return
        }
        #expect(group == CGRect(x: 0, y: 0, width: width, height: layout.height))
        #expect(radius == Radius.card)
        #expect(color == .surfaceSecondary)
        let bodyFill = try #require(fills(layout).first { $0.color == .surfaceWell })
        #expect(bodyFill.frame.minX == Spacing.inset)
        #expect(bodyFill.frame.width == width - Spacing.inset * 2)
        #expect(bodyFill.frame.minY == Spacing.inset + ConversationLayouts.cardHeaderHeight)
        #expect(layout.height == bodyFill.frame.maxY + Spacing.inset)
        let button = try hit("card/copy", in: layout)
        #expect(button.frame.minY >= Spacing.inset && button.frame.maxY <= bodyFill.frame.minY)
        #expect(button.frame.maxX <= width - Spacing.inset)
        #expect(button.label == "Copy")
        #expect(symbols(layout).contains { $0.symbol == .clock && $0.color == .textSecondary })
        #expect(texts(layout) == ["Incident of December 3", "18 min"])
    }

    @Test func aWaitingCardTakesTheAccentFillAndNoOutline() throws {
        let layout = card(.waiting, footer: footer)

        let group = try #require(fills(layout).first)
        #expect(group.color == .groupShownFill)
        #expect(group.frame == CGRect(x: 0, y: 0, width: width, height: layout.height))
        let strokes = layout.items.filter { item in
            if case .stroke = item { true } else { false }
        }
        #expect(strokes.isEmpty)
        #expect(symbols(layout).contains { $0.symbol == .clock && $0.color == .accent })
        // No word says it waits: the texts are the card's own and its buttons.
        #expect(Set(texts(layout)) == ["Incident of December 3", "18 min", "Refuse", "Approve"])
    }

    @Test(arguments: settled)
    func anAnsweredCardCollapsesToOneLine(state: CardDisplayState) throws {
        let layout = card(state, footer: footer)

        #expect(layout.height > 0)
        #expect(layout.height <= ConversationLayouts.cardHeaderHeight)
        #expect(layout.hits.count == 1)
        let open = try hit(CardCommand.open, in: layout)
        #expect(open.frame == CGRect(x: 0, y: 0, width: width, height: layout.height))
        #expect(open.isExpanded == false)
        #expect(!fills(layout).contains { $0.color == .surfaceWell }, "no body")
        #expect(texts(layout).first == "Incident of December 3")
        let (symbol, color): (Symbol, NativeColor) =
            switch state {
            case .answered: (.done, .success)
            case .declined: (.failed, .danger)
            default: (.remove, .textSecondary)
            }
        #expect(symbols(layout).map(\.symbol) == [symbol])
        #expect(symbols(layout).map(\.color) == [color])

        // Opened, the line heads the whole card again, without its footer: the question is settled.
        let opened = card(state, isOpen: true, footer: footer)
        #expect(fills(opened).first?.color == .surfaceSecondary)
        #expect(fills(opened).contains { $0.color == .surfaceWell })
        #expect(try hit(CardCommand.open, in: opened).isExpanded == true)
        #expect(!opened.hits.contains { $0.action == .command(CardCommand.answer) })
        #expect(!opened.hits.contains { $0.action == .command(CardCommand.decline) })
    }

    @Test func aSettledLineSaysTheAnswerAndItsTime() {
        let answered = card(.answered(summary: "Approved", time: "14:32"))
        let declined = card(.declined(comment: nil, time: "14:35"))

        #expect(texts(answered).contains { $0.hasSuffix("Approved") })
        #expect(texts(answered).last == "14:32")
        let time = answered.texts.last
        #expect(abs((time.map { $0.origin.x + $0.block.size.width } ?? 0) - (width - Spacing.inset - Spacing.sm)) < 1)
        #expect(texts(declined) == ["Incident of December 3", "14:35"])
    }

    @Test func theDeclineButtonIsLeftOfTheKindsButtons() throws {
        let layout = card(.waiting, footer: footer)

        let decline = try hit(CardCommand.decline, in: layout)
        let approve = try hit(CardCommand.answer, in: layout)
        #expect(decline.frame.maxX < approve.frame.minX)
        #expect(decline.frame.midY == approve.frame.midY)
        #expect(approve.frame.maxX == width - Spacing.inset, "the buttons end at the end of the card")
        #expect(approve.frame.maxY == layout.height - Spacing.inset)
        let bodyFill = try #require(fills(layout).first { $0.color == .surfaceWell })
        #expect(decline.frame.minY > bodyFill.frame.maxY)
        #expect(fills(layout).contains { $0.frame == approve.frame && $0.color == .accentFill })
        #expect(fills(layout).contains { $0.frame == decline.frame && $0.color == .fill })
    }

    @Test func aDangerButtonIsFilledRed() throws {
        let danger = CardFooter(
            decline: nil,
            buttons: [CardFooterButton(title: "Delete 3 branches", command: "card/answer", style: .danger)])
        let layout = card(.waiting, footer: danger)

        let delete = try hit(CardCommand.answer, in: layout)
        #expect(fills(layout).contains { $0.frame == delete.frame && $0.color == .dangerFill })
    }

    @Test func anEmptyFooterDrawsNothing() {
        let bare = card(.shown)
        let empty = card(.shown, footer: CardFooter(decline: nil, buttons: []))

        #expect(empty.height == bare.height)
        #expect(empty.hits.count == bare.hits.count)
    }

    @Test func aHeaderHoldsThreeButtonsAtMost() {
        let buttons = (0..<5).map { CardHeaderButton(symbol: .copy, command: "card/b\($0)", label: "B\($0)") }
        let layout = ConversationLayouts.card(
            header: CardHeader(symbol: .card, title: "Title", trailing: buttons), state: .shown, isOpen: false,
            footer: nil, width: width, locale: english, body: body(height: 0))

        #expect(layout.hits.map(\.action) == (0..<3).map { .command("card/b\($0)") })
        #expect(layout.height == Spacing.inset * 2 + ConversationLayouts.cardHeaderHeight)
    }

    @Test func theFallbackCardShowsItsText() {
        let header = CardHeader(symbol: .card, title: "A card of a newer service")
        let layout = ConversationLayouts.fallbackCard(
            header: header, text: "Three events, the last one failed.", width: width)

        #expect(texts(layout) == ["A card of a newer service", "Three events, the last one failed."])
        #expect(fills(layout).first?.color == .surfaceSecondary)
        #expect(fills(layout).contains { $0.color == .surfaceWell })
        // Without a text it still shows its title: never nothing.
        let bare = ConversationLayouts.fallbackCard(header: header, text: " \n", width: width)
        #expect(texts(bare) == ["A card of a newer service"])
        #expect(!fills(bare).contains { $0.color == .surfaceWell })
        #expect(bare.height == Spacing.inset * 2 + ConversationLayouts.cardHeaderHeight)
    }

    @Test func everyHitHasALabel() {
        let poster = RowLayout(width: width, height: 80)
        var layouts = [
            card(.shown, footer: footer), card(.waiting, footer: footer),
            CardBody.slot(entryID: "itm_1", height: 80, poster: poster, isActive: false, width: width, locale: english),
        ]
        for state in Self.settled {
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

    @Test func aSlotShowsItsPosterUntilActivated() throws {
        let poster = RowLayout(
            width: width, height: 120,
            items: [.fill(CGRect(x: 0, y: 0, width: width, height: 120), radius: 0, color: .surfaceWell)])

        let inactive = CardBody.slot(
            entryID: "itm_1", height: 200, poster: poster, isActive: false, width: width, locale: english)
        #expect(inactive.slots.isEmpty)
        #expect(inactive.hits.map(\.action) == [.command(CardCommand.activate)])
        #expect(inactive.hits.first?.frame == CGRect(x: 0, y: 0, width: width, height: 120))
        #expect(inactive.height == 120)
        #expect(fills(inactive).count == 1)

        let active = CardBody.slot(
            entryID: "itm_1", height: 200, poster: poster, isActive: true, width: width, locale: english)
        #expect(active.slots == [RowSlot(key: "card:itm_1", frame: CGRect(x: 0, y: 0, width: width, height: 200))])
        #expect(active.hits.isEmpty)
        #expect(active.height == 200)
        #expect(fills(active).count == 1, "the poster stays under the view until it draws")
    }

    @Test func aWellInsetsWhatItHolds() throws {
        let inner = RowLayout(
            width: 100, height: 30,
            items: [.fill(CGRect(x: 0, y: 0, width: 100, height: 30), radius: 0, color: .fill)])

        let well = CardBody.well(inner, width: 300)

        #expect(well.height == 30 + Spacing.s * 2)
        let fills = fills(well)
        #expect(fills.first?.frame == CGRect(x: 0, y: 0, width: 300, height: well.height))
        #expect(fills.first?.radius == Radius.well)
        #expect(fills.first?.color == .surfaceWell)
        #expect(fills.last?.frame.origin == CGPoint(x: Spacing.m, y: Spacing.s))
        #expect(CardBody.well(RowLayout(width: 100, height: 0), width: 300).items.isEmpty, "nothing drawn when empty")
    }

    @Test func keyValuesLineTheirValuesUp() {
        let layout = CardBody.keyValues(
            [("Branch", "feat/idle-compaction", mono: true), ("Commits", "4", mono: false)], width: 400)

        let texts = layout.texts
        #expect(texts.map(\.block.text.string) == ["Branch", "feat/idle-compaction", "Commits", "4"])
        #expect(texts[1].origin.x == texts[3].origin.x, "the values start in one column")
        #expect(texts[1].origin.x > texts[0].origin.x + texts[0].block.size.width)
        #expect(texts[2].origin.y > texts[0].origin.y)
        #expect(layout.height >= texts[3].origin.y + texts[3].block.size.height)
    }
}
