import AppKit
import Testing

@testable import DesignSystem

/// The body of the table card: its columns and rows, the sort a click on a header gives, its fold,
/// its copies as CSV and Markdown, and what VoiceOver says of it.
@Suite struct CardTableTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")

    private let columns: [TableCardContent.Column] = [
        .init(name: "Route", mono: true), .init(name: "Owner"), .init(name: "Calls", isNumeric: true),
        .init(name: "p95", isNumeric: true, unit: "ms"),
    ]

    /// A row of routes, nil for an empty cell.
    private func route(_ path: String, _ owner: String?, _ calls: Double?, _ p95: Double?) -> [TableCardContent.Cell] {
        [
            .text(path), owner.map { .text($0) } ?? .empty, calls.map { .number($0) } ?? .empty,
            p95.map { .number($0) } ?? .empty,
        ]
    }

    private var routes: [[TableCardContent.Cell]] {
        [
            route("GET /v1/sessions", "api", 18_204, 812),
            route("POST /v1/prompt", "runner", 4_381, 640.5),
            route("GET /v1/history", nil, nil, 402),
        ]
    }

    private func text(_ string: String, in layout: RowLayout) throws -> (block: TextBlock, origin: CGPoint) {
        try #require(layout.texts.first { $0.block.text.string == string })
    }

    private func font(_ text: (block: TextBlock, origin: CGPoint)) -> NSFont? {
        text.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
    }

    private func color(_ text: (block: TextBlock, origin: CGPoint)) -> NSColor? {
        text.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    /// The symbols a layout draws, in grey or not, and where.
    private func symbols(_ layout: RowLayout) -> [(symbol: Symbol, frame: CGRect)] {
        layout.items.compactMap { item in
            if case .symbol(let symbol, let frame, _, .textSecondary, _) = item { (symbol, frame) } else { nil }
        }
    }

    private func lines(_ layout: RowLayout) -> [(frame: CGRect, color: NativeColor)] {
        layout.items.compactMap { item in
            if case .fill(let frame, _, let color) = item, frame.height == Spacing.hairline {
                (frame, color)
            } else {
                nil
            }
        }
    }

    @Test func aTableDrawsItsHeadersOverItsRowsInTheirColumns() throws {
        let content = TableCardContent(columns: columns, rows: routes)

        let layout = ConversationLayouts.tableBody(content, width: width, locale: english)

        // The headers in grey on one line, the unit after the name, over a rule.
        let headers = try ["Route", "Owner", "Calls", "p95 (ms)"].map { try text($0, in: layout) }
        #expect(Set(headers.map(\.origin.y)).count == 1)
        #expect(headers.allSatisfy { color($0) == NativeColor.textSecondary.nsColor && !$0.block.isSelectable })
        let rules = lines(layout)
        #expect(rules.map(\.color) == [.rule, .separator, .separator], "a rule, then a line between two rows")
        #expect(rules.allSatisfy { $0.frame.minX == 0 && $0.frame.width == width })
        #expect(rules[0].frame.minY >= headers[0].origin.y + headers[0].block.size.height)

        // Text from the left of its column, numbers ending at its right, each row on one baseline.
        let path = try text("GET /v1/sessions", in: layout)
        let owner = try text("api", in: layout)
        let calls = try text("18,204", in: layout)
        let p95 = try text("812", in: layout)
        #expect(path.origin.x == headers[0].origin.x && owner.origin.x == headers[1].origin.x)
        #expect(calls.origin.x + calls.block.size.width == headers[2].origin.x + headers[2].block.size.width)
        #expect(p95.origin.x + p95.block.size.width == headers[3].origin.x + headers[3].block.size.width)
        let second = try text("640.5", in: layout)
        #expect(second.origin.x + second.block.size.width == p95.origin.x + p95.block.size.width)
        let baselines = [path, owner, calls, p95].map { $0.origin.y + $0.block.firstBaseline }
        #expect((baselines.max() ?? 0) - (baselines.min() ?? 0) < 0.5)
        #expect(font(path)?.isFixedPitch == true, "a mono column is monospaced")
        #expect(font(owner)?.isFixedPitch == false)
        #expect(path.block.isSelectable && calls.block.isSelectable, "a cell is text the reader selects")
        #expect(path.origin.y > rules[0].frame.maxY && path.origin.y + path.block.size.height <= rules[1].frame.minY)

        // An empty cell shows nothing, and the room left goes to the last column of text.
        #expect(!layout.texts.contains { $0.block.text.string.isEmpty })
        #expect(layout.texts.count == 4 + 4 + 4 + 2)
        #expect(layout.hits[1].frame.width > layout.hits[0].frame.width, "Owner takes the room left")
        #expect(p95.origin.x + p95.block.size.width <= width + 0.5, "the last number ends at the right")
        #expect(p95.origin.x + p95.block.size.width > width - 1)
        #expect(layout.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width + 0.5 }, "within its width")
        let bottom = layout.texts.map { $0.origin.y + $0.block.size.height }.max() ?? 0
        #expect(layout.height >= bottom && layout.height <= bottom + Spacing.xxs + 0.5)
        #expect(symbols(layout).isEmpty, "no chevron on a table in the order it came in")
    }

    @Test func aClickOnAHeaderSortsByItsColumn() throws {
        let content = TableCardContent(columns: columns, rows: routes, sort: .init(column: 3, descending: true))

        let layout = ConversationLayouts.tableBody(content, width: width, locale: english)

        // Each header is a button that sorts by its column, the sorted one marked by a grey chevron.
        let hits = layout.hits
        #expect(hits.map(\.action) == (0..<4).map { .command(TableCardCommand.sort($0)) })
        #expect(hits.map(\.label) == ["Sort by Route", "Sort by Owner", "Sort by Calls", "Sort by p95 (ms)"])
        #expect(hits.allSatisfy { $0.hoverFill == .fill })
        let header = try text("p95 (ms)", in: layout)
        #expect(hits[3].frame.contains(CGPoint(x: header.origin.x + 1, y: header.origin.y + 1)))
        let chevron = try #require(symbols(layout).first)
        #expect(layout.items.count { if case .symbol = $0 { true } else { false } } == 1)
        #expect(chevron.symbol == .chevronDown, "in grey")
        #expect(chevron.frame.maxX <= header.origin.x, "before the header of a number column")
        #expect(abs(chevron.frame.midY - (header.origin.y + header.block.size.height / 2)) < 1)

        // The rows show from the largest p95 down.
        let shown = ["812", "640.5", "402"].compactMap { string in layout.texts.first { $0.block.text.string == string }
        }
        #expect(shown.count == 3 && shown.map(\.origin.y) == shown.map(\.origin.y).sorted())

        let ascending = TableCardContent(columns: columns, rows: routes, sort: .init(column: 0, descending: false))
        let byRoute = ConversationLayouts.tableBody(ascending, width: width, locale: english)
        let upward = try #require(symbols(byRoute).first)
        let routeHeader = try text("Route", in: byRoute)
        #expect(
            upward.symbol == .chevronUp && upward.frame.minX >= routeHeader.origin.x + routeHeader.block.size.width)
    }

    @Test func aSortPutsTheEmptyCellsLastAndKeepsTheOrderOfEqualCells() {
        let rows: [[TableCardContent.Cell]] = [
            route("b", "file10", 2, nil), route("a", nil, 1, 5), route("c", "file2", 2, 5), route("d", "File1", nil, 1),
        ]
        func order(_ sort: TableCardContent.Sort?) -> [String] {
            TableCardContent(columns: columns, rows: rows, sort: sort).orderedRows.map { row in
                if case .text(let path) = row[0] { path } else { "" }
            }
        }

        #expect(order(nil) == ["b", "a", "c", "d"], "the order they came in")
        #expect(order(.init(column: 2, descending: false)) == ["a", "b", "c", "d"], "by value, the empty last")
        #expect(order(.init(column: 2, descending: true)) == ["b", "c", "a", "d"], "equal cells keep their order")
        #expect(order(.init(column: 3, descending: true)) == ["a", "c", "d", "b"])
        #expect(order(.init(column: 1, descending: false)) == ["d", "c", "b", "a"], "as the Finder sorts names")
        #expect(order(.init(column: 1, descending: true)) == ["b", "c", "d", "a"])
        #expect(TableCardContent(columns: columns, rows: rows, sort: .init(column: 4, descending: true)).sort == nil)
    }

    @Test func aClickTurnsTheOrderOfTheSortedColumnAround() {
        let unsorted = TableCardContent(columns: columns, rows: routes)
        let sorted = TableCardContent(columns: columns, rows: routes, sort: .init(column: 2, descending: true))

        #expect(unsorted.sort(afterClickOn: 0) == .init(column: 0, descending: false), "text from A to Z")
        #expect(unsorted.sort(afterClickOn: 2) == .init(column: 2, descending: true), "the largest numbers first")
        #expect(sorted.sort(afterClickOn: 2) == .init(column: 2, descending: false))
        #expect(sorted.sort(afterClickOn: 1) == .init(column: 1, descending: false))
    }

    @Test func aLongTableShowsItsFirstRowsUntilTheReaderAsksForAll() throws {
        let rows = (1...12).map { route("GET /r\($0)", nil, Double($0), nil) }

        let folded = ConversationLayouts.tableBody(
            TableCardContent(columns: columns, rows: rows), width: width, locale: english)
        let whole = ConversationLayouts.tableBody(
            TableCardContent(columns: columns, rows: rows, showsAllRows: true), width: width, locale: english)
        let inFrench = ConversationLayouts.tableBody(
            TableCardContent(columns: columns, rows: rows), width: width, locale: french)

        let shown = folded.texts.map(\.block.text.string).filter { $0.hasPrefix("GET") }
        #expect(shown == (1...8).map { "GET /r\($0)" })
        let fold = try #require(folded.hits.first { $0.action == .command(TableCardCommand.rows) })
        #expect(fold.label == "Show all 12 rows" && fold.isExpanded == false)
        let line = try text("Show all 12 rows", in: folded)
        #expect(line.origin.y > (try text("GET /r8", in: folded)).origin.y)
        #expect(color(line) == NativeColor.textSecondary.nsColor)
        #expect(folded.height >= fold.frame.maxY)

        #expect(whole.texts.filter { $0.block.text.string.hasPrefix("GET") }.count == 12)
        let less = try #require(whole.hits.first { $0.action == .command(TableCardCommand.rows) })
        #expect(less.label == "Show less" && less.isExpanded == true)
        #expect(inFrench.hits.contains { $0.label == "Voir les 12 lignes" })
        let frenchWhole = ConversationLayouts.tableBody(
            TableCardContent(columns: columns, rows: rows, showsAllRows: true), width: width, locale: french)
        #expect(frenchWhole.hits.contains { $0.label == "Réduire" })

        // The columns keep their widths as the rows unfold: the hidden rows count too.
        #expect(
            folded.hits.filter { $0.label.hasPrefix("Sort") }.map(\.frame)
                == whole.hits.filter {
                    $0.label.hasPrefix("Sort")
                }.map(\.frame))
        let eight = ConversationLayouts.tableBody(
            TableCardContent(columns: columns, rows: Array(rows.prefix(8))), width: width, locale: english)
        #expect(!eight.hits.contains { $0.action == .command(TableCardCommand.rows) }, "nothing to unfold")
    }

    @Test func aNumberIsWrittenForTheReader() throws {
        let content = TableCardContent(
            columns: columns, rows: [route("a", nil, 18_204, 0.25), route("b", nil, -1_500, 3)])

        let inFrench = ConversationLayouts.tableBody(content, width: width, locale: french)

        let calls = try #require(inFrench.texts.first { $0.block.text.string.hasPrefix("18") })
        #expect(calls.block.text.string.filter(\.isNumber) == "18204")
        #expect(calls.block.text.string != "18204" && !calls.block.text.string.contains(","), "grouped as in French")
        _ = try text("0,25", in: inFrench)
        let digits = try #require(font(calls))
        let ones = NSAttributedString(string: "111", attributes: [.font: digits]).size().width
        let eights = NSAttributedString(string: "888", attributes: [.font: digits]).size().width
        #expect(abs(ones - eights) < 0.01, "figures of one width, so the numbers of a column line up")
    }

    @Test func manyWideColumnsShareTheWidth() {
        let wide = (0..<8).map { TableCardContent.Column(name: "Column \($0)", isNumeric: $0 % 2 == 1) }
        let long = String(repeating: "word ", count: 40)
        let rows: [[TableCardContent.Cell]] = [(0..<8).map { $0 % 2 == 1 ? .number(123_456_789) : .text(long) }]

        let layout = ConversationLayouts.tableBody(
            TableCardContent(columns: wide, rows: rows), width: 300, locale: english)

        #expect(layout.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= 301 }, "within its width")
        let cut = layout.texts.filter { $0.block.text.string == long }
        #expect(cut.count == 4 && cut.allSatisfy { $0.block.size.height < 20 }, "a long cell is cut on one line")
    }

    @Test func aPathTooLongForItsColumnIsCutInItsMiddle() throws {
        let path = "GET /v1/sessions/:id/assets/:id/thumbnails/:size/download"
        let rows: [[TableCardContent.Cell]] = [[.text(path), .text(path)]]
        let content = TableCardContent(
            columns: [.init(name: "Route", mono: true), .init(name: "Note")], rows: rows)

        let layout = ConversationLayouts.tableBody(content, width: 240, locale: english)

        let cells = layout.texts.filter { $0.block.text.string == path }
        #expect(cells.count == 2)
        // The character drawn a few glyphs before the end of the line: of the path's end when it is
        // cut in its middle, of its start when it is cut at its end.
        let nearEnds = cells.map { cell in
            let style = cell.block.text.attributes(at: 0, effectiveRange: nil)
            let glyph = NSAttributedString(string: "M", attributes: style).size().width
            let point = CGPoint(x: cell.block.size.width - glyph * 2.5, y: cell.block.size.height / 2)
            return cell.block.characterIndex(at: point)
        }
        #expect(nearEnds[0] >= path.utf16.count - 5, "monospaced, the end of the path shows")
        #expect(nearEnds[1] < path.utf16.count / 2, "text, its end is cut")
    }

    @Test func aTableSaysItsRowsInEnglishAndFrench() {
        let content = TableCardContent(columns: columns, rows: routes, sort: .init(column: 3, descending: true))

        let inEnglish = ConversationLayouts.tableBody(content, width: width, locale: english).spokenText
        let inFrench = ConversationLayouts.tableBody(content, width: width, locale: french).spokenText

        #expect(
            inEnglish.components(separatedBy: "\n") == [
                "Sorted by p95 (ms), descending",
                "Route: GET /v1/sessions, Owner: api, Calls: 18,204, p95 (ms): 812",
                "Route: POST /v1/prompt, Owner: runner, Calls: 4,381, p95 (ms): 640.5",
                "Route: GET /v1/history, p95 (ms): 402",
            ])
        let frenchLines = inFrench.components(separatedBy: "\n")
        #expect(frenchLines.first == "Trié par p95 (ms), décroissant")
        #expect(frenchLines.last == "Route : GET /v1/history, p95 (ms) : 402")
        #expect(frenchLines.count == 4 && frenchLines[2].hasSuffix("p95 (ms) : 640,5"))
        let ascending = TableCardContent(columns: columns, rows: routes, sort: .init(column: 0, descending: false))
        let upward = ConversationLayouts.tableBody(ascending, width: width, locale: french).spokenText
        #expect(upward.hasPrefix("Trié par Route, croissant\n"))
        let quiet = ConversationLayouts.tableBody(
            TableCardContent(columns: columns, rows: routes), width: width, locale: english)
        #expect(quiet.spokenText.hasPrefix("Route: GET /v1/sessions"), "nothing said of an order it came in")
        #expect(
            ConversationLayouts.tableBody(content, width: width, locale: french).hits.map(\.label).last
                == "Trier par p95 (ms)")

        // The card reads it after its heading.
        let card = ConversationLayouts.card(
            header: CardHeader(symbol: .table, title: "Routes"), state: .shown, isOpen: false, isSending: false,
            buttons: [], actions: [], width: 512, locale: english
        ) { ConversationLayouts.tableBody(content, width: $0, locale: english) }
        #expect(card.spokenText.hasPrefix("Routes") && card.spokenText.hasSuffix("\n" + inEnglish))
    }
}

/// The copies of the table card, and the rows it completes.
extension CardTableTests {
    @Test func aTableCopiesAsCSVAndMarkdownInTheOrderItShows() {
        let rows: [[TableCardContent.Cell]] = [
            route("GET /a, b", "say \"hi\"", 1_234.5, nil),
            route("=HYPERLINK(\"x\")", "a|b", 2, 7),
            route("-1", nil, nil, 0.1),
        ]
        let content = TableCardContent(columns: columns, rows: rows, sort: .init(column: 2, descending: true))

        // A field with a comma or a quote is quoted, a formula kept as text.
        #expect(
            content.csv.components(separatedBy: "\n") == [
                "Route,Owner,Calls,p95 (ms)",
                #""GET /a, b","say ""hi""",1234.5,"#,
                #""'=HYPERLINK(""x"")",a|b,2,7"#,
                "'-1,,,0.1",
            ])
        #expect(
            content.markdown == """
                | Route | Owner | Calls | p95 (ms) |
                | --- | --- | ---: | ---: |
                | GET /a, b | say "hi" | 1234.5 |  |
                | =HYPERLINK("x") | a\\|b | 2 | 7 |
                | -1 |  |  | 0.1 |
                """)
        #expect(TableCardContent.plain(18_204) == "18204" && TableCardContent.plain(-0.5) == "-0.5")
    }

    @Test func theHeaderOffersTheTwoCopies() {
        let buttons = ConversationLayouts.tableHeaderButtons(locale: english)
        #expect(buttons.map(\.command) == [TableCardCommand.copyCSV, TableCardCommand.copyMarkdown])
        #expect(buttons.map(\.label) == ["Copy as CSV", "Copy as Markdown"])
        #expect(buttons.map(\.symbol) == [.copy, .fileText])
        #expect(
            ConversationLayouts.tableHeaderButtons(locale: french).map(\.label) == [
                "Copier en CSV", "Copier en Markdown",
            ])
        #expect(TableCardCommand.sortedColumn(of: TableCardCommand.sort(3)) == 3)
        #expect(TableCardCommand.sortedColumn(of: TableCardCommand.rows) == nil)
        #expect(TableCardCommand.sortedColumn(of: "card/table/sort/x") == nil)
    }

    @Test func aRowIsCompletedToItsColumns() {
        let content = TableCardContent(
            columns: columns, rows: [[.text("a")], route("b", "c", 1, 2) + [.text("extra")]])

        #expect(content.rows.map(\.count) == [4, 4])
        #expect(Array(content.rows[0].dropFirst()) == [.empty, .empty, .empty])
    }
}
