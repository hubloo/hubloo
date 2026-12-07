import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_table` (`TableCard`), mapped onto the design system: its columns and rows
/// drawn as a table the reader sorts with a click on a header, its first rows until the reader
/// unfolds them all, and two buttons of its header that copy it as CSV or as Markdown. The sort and
/// the fold are the state of the reader (`CardRowState.element`), never the card's. It hosts no
/// view and sends no answer.
extension CardRows {
    /// The keys of the state of the reader in `CardRowState.element`: the column the reader sorted
    /// by, its direction, and whether every row shows.
    enum TableState {
        static let column = "table.sort"
        static let descending = "table.descending"
        static let allRows = "table.rows"
    }

    /// The table card laid out at width, in the state the reader left it in.
    static func table(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard let content = tableContent(entry.card.table, state: state) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        return ConversationLayouts.card(
            header: header(entry, default: .table, trailing: ConversationLayouts.tableHeaderButtons(locale: locale)),
            state: displayState(entry, locale: locale), isOpen: state.isOpen, isSending: state.isSending, buttons: [],
            actions: actionButtons(entry), width: width, locale: locale
        ) { ConversationLayouts.tableBody(content, width: $0, locale: locale) }
    }

    /// The columns and rows of a table as the design system draws them, in the order the reader
    /// sorted them, else the order of the card, a sort by a column the card no longer has being
    /// none; nil for a table without a column or a row, which draws its fallback. A type this app
    /// does not know is text, a cell of neither kind or a number that is not one is empty, and a
    /// row holds a cell per column.
    static func tableContent(_ table: Hubloo_V1_TableCard, state: CardRowState) -> TableCardContent? {
        guard !table.columns.isEmpty, !table.rows.isEmpty else { return nil }
        let columns = table.columns.map { column in
            TableCardContent.Column(
                name: column.name, isNumeric: column.type == .number, unit: column.unit.isEmpty ? nil : column.unit,
                mono: column.mono)
        }
        let rows = table.rows.map { row in row.cells.map(tableCell) }
        let cardSort =
            table.hasSort
            ? TableCardContent.Sort(column: Int(table.sort.column), descending: table.sort.descending) : nil
        let readerSort = tableSort(state).flatMap { columns.indices.contains($0.column) ? $0 : nil }
        return TableCardContent(
            columns: columns, rows: rows, sort: readerSort ?? cardSort,
            showsAllRows: state.element[TableState.allRows] != nil)
    }

    /// A cell as the design system draws it.
    static func tableCell(_ cell: Hubloo_V1_TableCell) -> TableCardContent.Cell {
        switch cell.value {
        case .text(let text): text.isEmpty ? .empty : .text(text)
        case .number(let number): number.isFinite ? .number(number) : .empty
        case nil: .empty
        }
    }

    /// The sort the reader chose, nil before they chose one.
    static func tableSort(_ state: CardRowState) -> TableCardContent.Sort? {
        guard let column = state.element[TableState.column].flatMap({ Int($0) }) else { return nil }
        return TableCardContent.Sort(column: column, descending: state.element[TableState.descending] != nil)
    }

    /// The view the table card hosts in its slot: none.
    @MainActor
    static func tableView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the table card sends: none.
    static func tableAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the table card: a click on a header sorts by its column, or turns its order
    /// around; the line under the rows shows them all, or folds them back; the buttons of the header
    /// copy the table as it shows, every row, as CSV or Markdown. Returns whether the state changed,
    /// which a copy never does.
    @MainActor
    static func performTable(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        guard let content = tableContent(entry.card.table, state: state) else { return false }
        switch command {
        case TableCardCommand.rows:
            state.element[TableState.allRows] = content.showsAllRows ? nil : "all"
            return true
        case TableCardCommand.copyCSV:
            Pasteboard.copy(content.csv)
            return false
        case TableCardCommand.copyMarkdown:
            Pasteboard.copy(content.markdown)
            return false
        default:
            guard let column = TableCardCommand.sortedColumn(of: command), content.columns.indices.contains(column)
            else { return false }
            let sort = content.sort(afterClickOn: column)
            state.element[TableState.column] = String(sort.column)
            state.element[TableState.descending] = sort.descending ? "descending" : nil
            return true
        }
    }
}
