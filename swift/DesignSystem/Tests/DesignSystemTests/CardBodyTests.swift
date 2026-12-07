import AppKit
import Testing

@testable import DesignSystem

/// The pieces the bodies of cards share: the slot of a hosted body, the well, labels and values.
@Suite struct CardBodyTests {
    private let width: CGFloat = 512
    private let english = Locale(identifier: "en")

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

    @Test func aSlotShowsItsPosterUntilActivated() throws {
        let poster = RowLayout(
            width: width, height: 120,
            items: [.fill(CGRect(x: 0, y: 0, width: width, height: 120), radius: 0, color: .surfaceWell)])

        let inactive = CardBody.slot(
            entryID: "itm_1", height: 200, poster: poster, isActive: false, activateLabel: "Play", width: width)
        #expect(inactive.slots.isEmpty)
        #expect(inactive.hits.map(\.action) == [.command(CardCommand.activate)])
        #expect(inactive.hits.map(\.label) == ["Play"], "VoiceOver says the verb of the element")
        #expect(inactive.hits.first?.frame == CGRect(x: 0, y: 0, width: width, height: 120))
        #expect(inactive.height == 120)
        #expect(fills(inactive).count == 1)

        let active = CardBody.slot(
            entryID: "itm_1", height: 200, poster: poster, isActive: true, activateLabel: "Play", width: width)
        #expect(active.slots == [RowSlot(key: "card:itm_1", frame: CGRect(x: 0, y: 0, width: width, height: 200))])
        #expect(active.hits.isEmpty)
        #expect(active.height == 200)
        #expect(fills(active).count == 1, "the poster stays under the view until it draws")
    }

    @Test func anActiveSlotCutsItsPosterToItsHeight() throws {
        let label = TextBlock(NativeText.label("Linear\nEvery 5 min\nNotify", style: .text), width: 200)
        let poster = RowLayout(
            width: width, height: 120,
            items: [
                .fill(CGRect(x: 0, y: 0, width: width, height: 120), radius: 0, color: .surfaceWell),
                .text(label, origin: CGPoint(x: 0, y: 20), clip: nil),
                .symbol(
                    .clock, frame: CGRect(x: 0, y: 100, width: 13, height: 13), size: .medium,
                    color: .textSecondary, rotation: 0),
                .symbol(
                    .copy, frame: CGRect(x: 20, y: 0, width: 13, height: 13), size: .medium,
                    color: .textSecondary, rotation: 0),
            ])

        let active = CardBody.slot(
            entryID: "itm_1", height: 40, poster: poster, isActive: true, activateLabel: "Fill in", width: width)

        #expect(active.height == 40)
        let bounds = CGRect(x: 0, y: 0, width: width, height: 40)
        #expect(active.items.allSatisfy { bounds.contains($0.frame) }, "nothing spills past the slot")
        #expect(fills(active).map(\.frame) == [bounds])
        #expect(active.texts.count == 1, "the text is cut, not left out")
        #expect(active.items.count == 3, "the symbol under the slot is left out, the one inside kept")
        let inactive = CardBody.slot(
            entryID: "itm_1", height: 40, poster: poster, isActive: false, activateLabel: "Fill in", width: width)
        #expect(inactive.items.count == poster.items.count, "the poster shows whole until activated")
    }

    @Test func aTextShowsWhatItSaysAndNothingForBlanks() {
        let text = CardBody.text("Three events, the last one failed.", width: 300)

        #expect(text.texts.map(\.block.text.string) == ["Three events, the last one failed."])
        #expect(text.texts.first?.origin == .zero)
        #expect(text.texts.first?.block.isSelectable == true)
        #expect(text.height == text.texts.first?.block.size.height)
        let blank = CardBody.text(" \n", width: 300)
        #expect(blank.height == 0)
        #expect(blank.items.isEmpty)
    }

    @Test func aWellHugsWhatItHolds() throws {
        let inner = RowLayout(
            width: 100, height: 30,
            items: [.fill(CGRect(x: 0, y: 0, width: 100, height: 30), radius: 0, color: .fill)])

        let well = CardBody.well(inner, width: 300)

        #expect(well.height == 30 + Spacing.xxs * 2)
        let fills = fills(well)
        #expect(fills.first?.frame == CGRect(x: 0, y: 0, width: 100 + Spacing.s * 2, height: well.height))
        #expect(fills.first?.radius == Radius.tight)
        #expect(fills.first?.color == .fill)
        #expect(fills.last?.frame.origin == CGPoint(x: Spacing.s, y: Spacing.xxs))
        let wide = RowLayout(
            width: 400, height: 30,
            items: [.fill(CGRect(x: 0, y: 0, width: 400, height: 30), radius: 0, color: .fill)])
        #expect(CardBody.well(wide, width: 300).items.first?.frame.width == 300, "never wider than its width")
        #expect(CardBody.well(RowLayout(width: 100, height: 0), width: 300).items.isEmpty, "nothing drawn when empty")
    }

    @Test func keyValuesLineTheirValuesUp() {
        let layout = CardBody.keyValues(
            [("Branch", "feat/idle-compaction", mono: true), ("Commits", "4", mono: false)], width: 400)

        let texts = layout.texts
        #expect(texts.map(\.block.text.string) == ["Branch", "feat/idle-compaction", "Commits", "4"])
        #expect(texts[1].origin.x == texts[3].origin.x, "the values start in one column")
        #expect(texts[1].origin.x > texts[0].origin.x + texts[0].block.size.width)
        #expect(texts[0].origin.x == 0 && texts[2].origin.x == 0, "the labels start under the title")
        #expect(texts[2].origin.y == texts[0].origin.y + texts[0].block.size.height + Spacing.xxxs, "tight rows")
        #expect(layout.height >= texts[3].origin.y + texts[3].block.size.height)
    }

    @Test func aFoldSaysHowManyItCutsAsTheTranscriptDoes() throws {
        let french = Locale(identifier: "fr")
        let fold = CardBody.fold(
            shown: 8, total: 24, unit: .rows, isOpen: false, command: "card/table/fold", width: 400, locale: english)

        #expect(fold.texts.map(\.block.text.string) == ["Show all 24 rows"])
        let hit = try #require(fold.hits.first)
        #expect(fold.hits.count == 1)
        #expect(hit.action == .command("card/table/fold"))
        #expect(hit.label == "Show all 24 rows" && hit.isExpanded == false)
        #expect(hit.frame.minX == 0 && hit.frame.minY == Spacing.xxxs, "a hairline under the content it cuts")
        #expect(fold.height == hit.frame.maxY)
        // The line of a block of code of the transcript, drawn the same: a chevron, then its text.
        let transcript = FoldFooterLayout(title: "Show all 24 rows", isExpanded: false)
            .layout(at: CGPoint(x: 0, y: Spacing.xxxs))
        #expect(fold.items.map(\.frame) == transcript.items.map(\.frame))
        #expect(hit.frame == transcript.frame)

        let open = CardBody.fold(
            shown: 8, total: 24, unit: .lines, isOpen: true, command: "c", width: 400, locale: english)
        #expect(open.texts.map(\.block.text.string) == ["Show less"])
        #expect(open.hits.first?.isExpanded == true)
        let counts: [(Int, CardFoldUnit)] = [(24, .lines), (24, .rows), (1, .lines), (1, .rows)]
        let words = counts.map { CardBody.foldTitle(total: $0, unit: $1, isOpen: false, locale: english) }
        #expect(words == ["Show all 24 lines", "Show all 24 rows", "Show 1 line", "Show 1 row"])
        let mots = counts.map { CardBody.foldTitle(total: $0, unit: $1, isOpen: false, locale: french) }
        #expect(mots == ["Voir les 24 lignes", "Voir les 24 lignes", "Voir 1 ligne", "Voir 1 ligne"])
        #expect(CardBody.foldTitle(total: 3, unit: .rows, isOpen: true, locale: french) == "Réduire")
        // Nothing to unfold, nothing drawn.
        let whole = CardBody.fold(
            shown: 8, total: 8, unit: .rows, isOpen: false, command: "c", width: 400, locale: english)
        #expect(whole.height == 0 && whole.items.isEmpty && whole.hits.isEmpty)
    }

    @Test func aRowOfButtonsIsDrawnAsTheFooterAndWraps() throws {
        let options = ["A sidebar of sections", "Tabs at the top", "One long page"].enumerated().map {
            CardFooterButton(title: $1, command: "card/choice/\($0)", style: $0 == 0 ? .primary : .secondary)
        }

        let wide = CardBody.buttons(options, width: 600)
        #expect(wide.hits.map(\.action) == (0..<3).map { RowAction.command("card/choice/\($0)") })
        #expect(wide.hits.map(\.label) == options.map(\.title))
        let frames = wide.hits.map(\.frame)
        #expect(frames.first?.minX == 0, "from the left of the body")
        #expect(Set(frames.map(\.minY)) == [0], "one row while they fit")
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $1.minX - $0.maxX == Spacing.s })
        #expect(wide.height == frames.first?.height)
        // The buttons of the footer of a card: the same fills, radius and height.
        let drawn = fills(wide)
        #expect(drawn.map(\.frame) == frames)
        #expect(drawn.map(\.color) == [.accentFill, .fill, .fill])
        #expect(drawn.allSatisfy { $0.radius == Radius.tight })
        let card = ConversationLayouts.card(
            header: CardHeader(symbol: .card, title: "Which layout?"),
            state: .waiting(decline: .dismiss(locale: english)), isOpen: false, isSending: false, buttons: [],
            actions: [], width: 600, locale: english
        ) { RowLayout(width: $0, height: 0) }
        #expect(card.hits.first?.frame.height == frames.first?.height)

        // Too narrow for all three, they go on to a row under.
        let narrow = CardBody.buttons(options, width: (frames[1].maxX + frames[2].minX) / 2)
        let rows = narrow.hits.map(\.frame.minY)
        #expect(rows[0] == rows[1] && rows[2] > rows[1], "the last one goes under")
        #expect(narrow.hits[2].frame.minX == 0)
        #expect(narrow.height == narrow.hits[2].frame.maxY)

        // A button not ready yet is grey and takes no click.
        var disabled = options
        disabled[0].isEnabled = false
        let row = CardBody.buttons(disabled, width: 600)
        #expect(row.hits.count == 2)
        #expect(fills(row).first?.color == .fill)
        #expect(CardBody.buttons([], width: 600).height == 0)
    }
}
