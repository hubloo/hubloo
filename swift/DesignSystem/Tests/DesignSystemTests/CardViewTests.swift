import AppKit
import Testing

@testable import DesignSystem

/// The body of the view card: the components of the catalogue drawn on the one surface of the card,
/// its folded lists, its links, and what VoiceOver says of it.
@Suite struct CardViewTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")

    private func text(_ string: String, in layout: RowLayout) throws -> (block: TextBlock, origin: CGPoint) {
        try #require(layout.texts.first { $0.block.text.string == string })
    }

    private func color(of text: (block: TextBlock, origin: CGPoint)) -> NSColor? {
        text.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    /// The rounded fills a layout draws, the bars and the rules, from the top.
    private func fills(_ layout: RowLayout) -> [(frame: CGRect, color: NativeColor)] {
        layout.items.compactMap { item in
            if case .fill(let frame, _, let color) = item { (frame, color) } else { nil }
        }
    }

    private func table(_ name: String, _ status: ActivityStatus, _ value: String? = nil) -> ViewCardContent.Node {
        .row(ViewCardContent.Row(text: name, mono: true, leading: .status(status), value: value))
    }

    @Test func rowsLineUpTheirIconsTextsAndValues() throws {
        let content = ViewCardContent(nodes: [
            .section(
                ViewCardContent.Section(
                    title: "Tables", trailing: "34 / 120",
                    children: [
                        table("users", .done, "1.2M rows"),
                        table("events", .working, "2.1M of 9.8M"),
                        .row(ViewCardContent.Row(text: "Read the plan", leading: .symbol(.document))),
                        .row(ViewCardContent.Row(text: "No icon of its own", value: "38 s", valueTone: .danger)),
                    ]))
        ])

        let layout = ConversationLayouts.viewBody(content, width: width, locale: english)

        let rows = try ["users", "events", "Read the plan", "No icon of its own"].map { try text($0, in: layout) }
        #expect(Set(rows.map(\.origin.x)).count == 1, "the texts start at one place, past the column of the icons")
        #expect(rows[0].origin.x == IconSize.medium.slot + Spacing.xs)
        let title = try text("Tables", in: layout)
        #expect(title.origin.x == 0 && title.origin.y < rows[0].origin.y, "the title over its rows")
        // The values end at the end of the line, on the baseline of their text.
        let values = try ["34 / 120", "1.2M rows", "2.1M of 9.8M", "38 s"].map { try text($0, in: layout) }
        for (value, row) in zip(values, [title, rows[0], rows[1], rows[3]]) {
            #expect(abs(value.origin.x + value.block.size.width - width) < 0.5)
            let baseline = row.origin.y + row.block.firstBaseline
            #expect(abs(value.origin.y + value.block.firstBaseline - baseline) < 0.5)
        }
        #expect(color(of: try text("1.2M rows", in: layout)) == NativeColor.textSecondary.nsColor)
        #expect(color(of: try text("38 s", in: layout)) == NativeColor(TextTone.danger).nsColor, "its tone")
        // A finished row draws its check, a running one its spinner, a symbol in grey.
        let symbols = layout.items.compactMap { item -> (Symbol, NativeColor)? in
            if case .symbol(let symbol, _, _, let color, _) = item { (symbol, color) } else { nil }
        }
        #expect(symbols.map(\.0) == [.done, .document])
        #expect(symbols.map(\.1) == [.success, .textSecondary], "a symbol is grey")
        let spinners = layout.items.compactMap { item -> (CGRect, NativeColor)? in
            if case .spinner(let frame, let color) = item { (frame, color) } else { nil }
        }
        #expect(spinners.count == 1, "the running table turns")
        #expect(spinners.first?.1 == .textSecondary, "as a running tool of the transcript: small and grey")
        #expect(spinners.first?.0.height == IconSize.small.points)
        #expect(spinners.first?.0.midX == IconSize.medium.slot / 2, "in the column of the icons")
        #expect(layout.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width + 0.5 }, "within its width")
        #expect(layout.height >= (layout.items.map(\.frame.maxY).max() ?? 0))
        #expect(layout.hits.isEmpty, "nothing to fold")
    }

    @Test func aProgressRowDrawsItsBarBetweenItsLabelAndItsValue() throws {
        let content = ViewCardContent(nodes: [
            .progress(ViewCardContent.Progress(label: "Copied", fraction: 0.28)),
            .progress(
                ViewCardContent.Progress(label: "Indexes rebuilt", fraction: 0.5, value: "3 / 6", tone: .warning)),
            .progress(ViewCardContent.Progress(label: "Vacuum", fraction: 0)),
        ])

        let layout = ConversationLayouts.viewBody(content, width: width, locale: english)

        let bars = fills(layout)
        #expect(bars.count == 5, "two tracks filled, one empty")
        #expect(bars.allSatisfy { $0.frame.height == Size.bar })
        let (track, fill) = (bars[0], bars[1])
        #expect(track.color == .strongFill && fill.color == .accent)
        #expect(abs(fill.frame.width - track.frame.width * 0.28) < 0.5)
        #expect(bars[3].color == .attention, "its tone")
        let copied = try text("Copied", in: layout)
        let indexes = try text("Indexes rebuilt", in: layout)
        #expect(track.frame.minX > indexes.origin.x + indexes.block.size.width, "the labels share one column")
        #expect(Set(bars.filter { $0.color == .strongFill }.map(\.frame.minX)).count == 1, "the bars start together")
        let percent = try text("28%", in: layout)
        #expect(percent.origin.x > track.frame.maxX && abs(percent.origin.x + percent.block.size.width - width) < 0.5)
        #expect(track.frame.midY > copied.origin.y && track.frame.midY < copied.origin.y + copied.block.size.height)
        #expect(layout.texts.contains { $0.block.text.string == "3 / 6" })
    }

    @Test func tilesShareTheWidthWithoutABox() throws {
        let content = ViewCardContent(nodes: [
            .columns(
                ViewCardContent.Columns(
                    children: [
                        .tile(ViewCardContent.Tile(label: "Rows copied", value: "3.4", unit: "M")),
                        .tile(ViewCardContent.Tile(label: "Rate", value: "41k", unit: "rows/s", fraction: 0.6)),
                        .tile(ViewCardContent.Tile(label: "Time left", value: "6", unit: "min")),
                    ], divided: true))
        ])

        let layout = ConversationLayouts.viewBody(content, width: width, locale: english)

        let labels = try ["Rows copied", "Rate", "Time left"].map { try text($0, in: layout) }
        let lefts = labels.map(\.origin.x)
        #expect(lefts[0] == 0 && abs((lefts[2] - lefts[1]) - (lefts[1] - lefts[0])) < 0.5, "columns of one width")
        let figure = try text("3.4 M", in: layout)
        #expect(figure.origin.y > labels[0].origin.y, "the figure under its label")
        let rules = fills(layout).filter { $0.frame.width == Spacing.hairline }
        #expect(rules.count == 2 && rules.allSatisfy { $0.color == .separator })
        #expect(rules.allSatisfy { $0.frame.minX > lefts[0] && $0.frame.maxX < lefts[2] })
        let bars = fills(layout).filter { $0.frame.height == Size.bar }
        #expect(bars.count == 2 && bars.allSatisfy { $0.frame.minX == lefts[1] }, "the bar of the one tile with one")
        #expect(fills(layout).count == 4, "no box around a tile: the card is the one surface")
    }

    @Test func aFoldedListShowsItsFirstChildrenAndALineThatUnfoldsTheRest() throws {
        let tables = (1...7).map { table("table_\($0)", .pending) }
        let nested = ViewCardContent.FoldedList(visibleCount: 1, children: [table("a", .done), table("b", .done)])
        let hidden = ViewCardContent.Node.section(ViewCardContent.Section(children: [.folded(nested)]))
        let content = ViewCardContent(nodes: [
            .folded(ViewCardContent.FoldedList(visibleCount: 5, children: tables + [hidden])),
            .folded(ViewCardContent.FoldedList(visibleCount: 1, moreLabel: "Older runs", children: tables)),
        ])

        let folded = ConversationLayouts.viewBody(content, width: width, locale: english)

        #expect(folded.texts.filter { $0.block.text.string.hasPrefix("table_") }.count == 6)
        let more = try text("3 more", in: folded)
        #expect(more.origin.x == IconSize.medium.slot + Spacing.xs, "in the column of the texts")
        #expect(!more.block.isSelectable)
        let first = try #require(folded.hits.first { $0.action == .command(ConversationLayouts.viewFoldCommand(0)) })
        #expect(first.isExpanded == false && first.label == "3 more" && first.hoverFill == .fill)
        #expect(first.frame.contains(CGPoint(x: more.origin.x + 1, y: more.origin.y + 1)))
        // The second list on the page is the third: the hidden one keeps its index.
        #expect(folded.hits.contains { $0.action == .command(ConversationLayouts.viewFoldCommand(2)) })
        #expect(try text("Older runs", in: folded).origin.y > more.origin.y)

        let unfolded = ConversationLayouts.viewBody(content, unfolded: [0], width: width, locale: french)

        #expect(unfolded.texts.filter { $0.block.text.string.hasPrefix("table_") }.count == 8)
        let less = try #require(unfolded.hits.first { $0.action == .command(ConversationLayouts.viewFoldCommand(0)) })
        #expect(less.isExpanded == true && less.label == "Réduire")
        let nestedFold = try #require(
            unfolded.hits.first { $0.action == .command(ConversationLayouts.viewFoldCommand(1)) })
        #expect(nestedFold.label == "1 autre", "the nested list, now shown, in French")
        let shown = unfolded.texts.map(\.block.text.string)
        #expect(shown.contains("a") && !shown.contains("b"))
        #expect(unfolded.height > folded.height)
        #expect(ConversationLayouts.viewFoldCommand(4).hasPrefix(ConversationLayouts.viewFoldPrefix))
    }

    @Test func aViewOpensOnlyTheLinksAMessageWouldOpen() throws {
        let safe = try #require(URL(string: "https://wiki.example.com/plan"))
        let script = try #require(URL(string: "javascript:alert(1)"))
        let content = ViewCardContent(nodes: [
            .section(
                ViewCardContent.Section(
                    title: "Tables", link: safe,
                    children: [
                        .row(ViewCardContent.Row(text: "users", link: safe)),
                        .link(ViewCardContent.Link(label: "Migration plan", url: safe)),
                        .link(ViewCardContent.Link(label: "Run it", url: script)),
                    ]))
        ])

        let layout = ConversationLayouts.viewBody(content, width: width, locale: english)

        for label in ["Tables", "users", "Migration plan"] {
            let linked = try text(label, in: layout)
            #expect(linked.block.text.attribute(.link, at: 0, effectiveRange: nil) as? URL == safe, "\(label)")
            #expect(color(of: linked) == NativeColor.accentText.nsColor, "written as the links of a message")
        }
        let plain = try text("Run it", in: layout)
        #expect(plain.block.text.attribute(.link, at: 0, effectiveRange: nil) == nil)
        #expect(color(of: plain) == NativeColor.textPrimary.nsColor, "an address no link opens looks like text")
    }

    @Test func aViewIsReadALineAtATimeWithItsStatesAndTonesInWords() {
        let content = ViewCardContent(nodes: [
            .section(
                ViewCardContent.Section(
                    title: "Tables", trailing: "34 / 120",
                    children: [
                        .progress(ViewCardContent.Progress(label: "Copied", fraction: 0.28, tone: .success)),
                        table("users", .done, "1.2M rows"),
                        .row(
                            ViewCardContent.Row(
                                text: "Fix the build", code: "a1b2c3", value: "failing", valueTone: .danger,
                                diff: ViewCardContent.Diff(added: 12, removed: 3))),
                    ])),
            .columns(
                ViewCardContent.Columns(children: [
                    .tile(ViewCardContent.Tile(label: "Rate", value: "41k", unit: "rows/s")),
                    .status(.failed), .diff(ViewCardContent.Diff(added: 48, removed: 0)),
                ])),
        ])

        let inEnglish = ConversationLayouts.viewBody(content, width: width, locale: english).spokenText
        let inFrench = ConversationLayouts.viewBody(content, width: width, locale: french).spokenText

        #expect(
            inEnglish.components(separatedBy: "\n") == [
                "Tables, 34 / 120",
                "Copied, 28%, success",
                "Finished, users, 1.2M rows",
                "a1b2c3 Fix the build, failing, danger, 12 lines added, 3 lines removed",
                "Rate, 41k rows/s, Failed, 48 lines added",
            ])
        let lines = inFrench.components(separatedBy: "\n")
        #expect(lines.count == 5)
        #expect(lines[1].hasPrefix("Copied, 28") && lines[1].hasSuffix("succès"))
        #expect(lines[2] == "Terminé, users, 1.2M rows")
        #expect(lines[3] == "a1b2c3 Fix the build, failing, danger, 12 lignes ajoutées, 3 lignes supprimées")
        #expect(lines[4] == "Rate, 41k rows/s, Échec, 48 lignes ajoutées")
        let tones = ViewTone.allCases
        #expect(tones.map { $0.spokenName(locale: english) } == [nil, nil, "success", "warning", "danger", "merged"])
        #expect(
            tones.map { $0.spokenName(locale: french) } == [nil, nil, "succès", "avertissement", "danger", "fusionné"])
        // The card reads it after its heading.
        let card = ConversationLayouts.card(
            header: CardHeader(symbol: .moduleView, title: "Migration"), state: .shown, isOpen: false,
            isSending: false, buttons: [], actions: [], width: width, locale: english
        ) { ConversationLayouts.viewBody(content, width: $0, locale: english) }
        #expect(card.spokenText.hasPrefix("Migration") && card.spokenText.hasSuffix("\n" + inEnglish))
    }
}
