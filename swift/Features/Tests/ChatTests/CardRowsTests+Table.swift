import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The table card: its columns and rows mapped onto the table of the design system, and the sort
/// and the fold the reader chooses, which the chat keeps.
extension CardRowsTests {
    /// A cell of a table: a text, a number, or nil for an empty one.
    static func cell(_ value: Any?) -> Hubloo_V1_TableCell {
        .with { cell in
            switch value {
            case let text as String: cell.text = text
            case let number as Double: cell.number = number
            case let number as Int: cell.number = Double(number)
            default: break
            }
        }
    }

    /// A card of `show_table` holding the slowest routes, in the order given, sorted by sort.
    static func table(_ rows: [[Any?]], sort: Hubloo_V1_TableSort? = nil) -> Hubloo_V1_Card {
        .with {
            $0.cardID = "crd_4"
            $0.toolName = "show_table"
            $0.title = "Slowest routes"
            $0.fallbackText = "| Route | Calls | p95 (ms) |"
            $0.symbol = "tablecells"
            $0.state = .shown
            $0.table = .with { table in
                table.columns = [
                    .with {
                        $0.name = "Route"
                        $0.type = .text
                        $0.mono = true
                    },
                    .with {
                        $0.name = "Calls"
                        $0.type = .number
                    },
                    .with {
                        $0.name = "p95"
                        $0.type = .number
                        $0.unit = "ms"
                    },
                ]
                table.rows = rows.map { row in .with { $0.cells = row.map(cell) } }
                if let sort { table.sort = sort }
            }
        }
    }

    static let routes: [[Any?]] = [
        ["GET /v1/sessions", 18_204, 812], ["POST /v1/prompt", 4_381, 640], ["GET /v1/history", nil, 402],
    ]

    static func sorted(_ column: Int32, descending: Bool) -> Hubloo_V1_TableSort {
        .with {
            $0.column = column
            $0.descending = descending
        }
    }

    @Test func aTableMapsItsColumnsAndCellsOntoTheDesignSystem() throws {
        var card = Self.table(
            [["GET /", 1, 2.5], ["", Double.nan, nil], ["short row"]], sort: Self.sorted(2, descending: true))
        card.table.columns[1].type = .UNRECOGNIZED(7)

        let content = try #require(CardRows.tableContent(card.table, state: CardRowState()))

        #expect(content.columns.map(\.name) == ["Route", "Calls", "p95"])
        #expect(content.columns.map(\.isNumeric) == [false, false, true], "a type of a newer service is text")
        #expect(content.columns.map(\.unit) == [nil, nil, "ms"])
        #expect(content.columns.map(\.mono) == [true, false, false])
        #expect(
            content.rows == [
                [.text("GET /"), .number(1), .number(2.5)], [.empty, .empty, .empty],
                [.text("short row"), .empty, .empty],
            ], "an empty text, a number that is none and a missing cell are empty")
        #expect(content.sort == .init(column: 2, descending: true), "the order of the card")
        #expect(!content.showsAllRows)

        #expect(CardRows.tableContent(Self.table([]).table, state: CardRowState()) == nil, "no row")
        var bare = Self.table(Self.routes)
        bare.table.columns = []
        #expect(CardRows.tableContent(bare.table, state: CardRowState()) == nil, "no column")
        let beyond = Self.table(Self.routes, sort: Self.sorted(9, descending: false))
        #expect(CardRows.tableContent(beyond.table, state: CardRowState())?.sort == nil, "a column it does not have")
        var stale = CardRowState()
        stale.element[CardRows.TableState.column] = "7"
        let replaced = Self.table(Self.routes, sort: Self.sorted(1, descending: true))
        #expect(
            CardRows.tableContent(replaced.table, state: stale)?.sort == .init(column: 1, descending: true),
            "the reader's sort by a column the card no longer has gives way to the card's")
    }

    @Test func aTableCardDrawsItsRowsAndItsCopies() throws {
        let laid = cardLayout(Self.table(Self.routes, sort: Self.sorted(2, descending: true)))

        #expect(texts(laid).contains("Slowest routes") && texts(laid).contains("GET /v1/sessions"))
        #expect(texts(laid).contains("p95 (ms)") && texts(laid).contains("18,204"))
        #expect(!texts(laid).contains("| Route | Calls | p95 (ms) |"), "the rows, not the fallback")
        #expect(hit(TableCardCommand.copyCSV, in: laid)?.label == "Copy as CSV")
        #expect(hit(TableCardCommand.copyMarkdown, in: laid)?.label == "Copy as Markdown")
        #expect(hit(TableCardCommand.sort(2), in: laid)?.label == "Sort by p95 (ms)")
        #expect(laid.spokenText.contains("Sorted by p95 (ms), descending"))
        #expect(hit(TableCardCommand.rows, in: laid) == nil, "three rows fold nothing")

        var empty = Self.table(Self.routes)
        empty.table.rows = []
        #expect(texts(cardLayout(empty)).contains("| Route | Calls | p95 (ms) |"), "an empty table draws its fallback")
    }

    @Test func aClickOnAHeaderSortsTheTableForTheReader() async throws {
        let entry = Self.entry(Self.table(Self.routes, sort: Self.sorted(2, descending: true)))
        var state = CardRowState()
        func order() throws -> [String] {
            let content = try #require(CardRows.tableContent(entry.card.table, state: state))
            return content.orderedRows.compactMap { row in if case .text(let route) = row[0] { route } else { nil } }
        }
        #expect(try order() == ["GET /v1/sessions", "POST /v1/prompt", "GET /v1/history"])

        func perform(_ command: String) async -> Bool {
            await CardRows.perform(command, entry: entry, state: &state, context: CardContext())
        }

        // The column sorted turns around; another sorts its text from A to Z.
        var changed = await perform(TableCardCommand.sort(2))
        #expect(changed)
        #expect(try order() == ["GET /v1/history", "POST /v1/prompt", "GET /v1/sessions"])
        changed = await perform(TableCardCommand.sort(0))
        #expect(changed)
        #expect(try order() == ["GET /v1/history", "GET /v1/sessions", "POST /v1/prompt"])
        changed = await perform(TableCardCommand.sort(1))
        #expect(changed)
        #expect(try order() == ["GET /v1/sessions", "POST /v1/prompt", "GET /v1/history"], "largest first, empty last")
        let laid = cardLayout(entry.card, state: state)
        #expect(laid.spokenText.contains("Sorted by Calls, descending"))

        let before = state
        let beyond = await perform(TableCardCommand.sort(3))
        let unknown = await perform("card/table/other")
        let key = await perform(CardKey.digit(1))
        #expect(!beyond && !unknown && !key)
        #expect(state == before, "a column the table does not have, a command or a key it does not take")
    }

    @Test func theLineUnderTheRowsShowsThemAllAndFoldsThemBack() async throws {
        let rows = (1...11).map { (index: Int) -> [Any?] in ["GET /r" + String(index), index, nil] }
        let entry = Self.entry(Self.table(rows))
        var state = CardRowState()

        let folded = cardLayout(entry.card, state: state)
        #expect(hit(TableCardCommand.rows, in: folded)?.label == "Show all 11 rows")
        #expect(texts(folded).contains("GET /r8") && !texts(folded).contains("GET /r9"))

        let unfolded = await CardRows.perform(
            TableCardCommand.rows, entry: entry, state: &state, context: CardContext())
        #expect(unfolded)
        let whole = cardLayout(entry.card, state: state)
        #expect(texts(whole).contains("GET /r11"))
        #expect(hit(TableCardCommand.rows, in: whole)?.label == "Show less")

        let folds = await CardRows.perform(TableCardCommand.rows, entry: entry, state: &state, context: CardContext())
        #expect(folds)
        #expect(state == CardRowState(), "folded back as it was")
    }

    @Test func theChatKeepsTheSortOfTheReader() async {
        let (model, _) = model()
        let entry = Self.entry(Self.table(Self.routes))

        await model.perform(card: TableCardCommand.sort(1), on: entry)

        #expect(model.cardState(entry.id).element[CardRows.TableState.column] == "1")
        #expect(commands.cards.isEmpty, "sorting sends the agent nothing")
    }
}
