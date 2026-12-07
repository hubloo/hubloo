import Foundation

/// TableCardContent is what a table card shows: rows of values under named columns, in the order
/// the reader sorted them, its first rows until the reader asks for them all.
public struct TableCardContent: Sendable, Hashable {
    /// The rows a table shows before the line that shows them all.
    public static let foldedRows = 8

    /// Column is one column of a table.
    public struct Column: Sendable, Hashable {
        /// The header of the column.
        public var name: String
        /// Whether its cells are numbers: they then stand on the right, in figures of one width,
        /// and sort by value.
        public var isNumeric: Bool
        /// The unit of its numbers, which its header names; nil for none.
        public var unit: String?
        /// Whether its text is code, a path or an identifier, set in the monospaced style.
        public var mono: Bool

        public init(name: String, isNumeric: Bool = false, unit: String? = nil, mono: Bool = false) {
            self.name = name
            self.isNumeric = isNumeric
            self.unit = unit
            self.mono = mono
        }
    }

    /// Cell is one cell of a table.
    public enum Cell: Sendable, Hashable {
        /// Nothing, which shows nothing and sorts last.
        case empty
        /// A text, on one line.
        case text(String)
        /// A number, which the card writes in the language of the reader.
        case number(Double)
    }

    /// Sort is an order of the rows of a table: by the cells of a column, the empty ones last
    /// whatever the direction, rows of equal cells in the order they came.
    public struct Sort: Sendable, Hashable {
        /// The index of the column.
        public var column: Int
        /// Whether the rows go from the largest value to the smallest, or from Z to A.
        public var descending: Bool

        public init(column: Int, descending: Bool) {
            self.column = column
            self.descending = descending
        }
    }

    /// The columns, in the order they are shown.
    public var columns: [Column]
    /// The rows in the order the agent gave them, a cell per column.
    public var rows: [[Cell]]
    /// The order the rows show in; nil for the order they came in.
    public var sort: Sort?
    /// Whether every row shows, rather than the first `foldedRows`.
    public var showsAllRows: Bool

    /// A table of columns and rows; a row is cut or completed with empty cells to hold a cell per
    /// column, and a sort by a column the table does not have is none.
    public init(columns: [Column], rows: [[Cell]], sort: Sort? = nil, showsAllRows: Bool = false) {
        self.columns = columns
        self.rows = rows.map { row in
            Array(row.prefix(columns.count)) + Array(repeating: .empty, count: max(columns.count - row.count, 0))
        }
        self.sort = sort.flatMap { columns.indices.contains($0.column) ? $0 : nil }
        self.showsAllRows = showsAllRows
    }

    /// The rows in the order they show in.
    public var orderedRows: [[Cell]] {
        guard let sort else { return rows }
        return rows.enumerated().sorted { lhs, rhs in
            switch Self.order(lhs.element[sort.column], rhs.element[sort.column], descending: sort.descending) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// The order a click on the header of a column gives: the other direction on the column the
    /// rows are sorted by; on another, the largest numbers first, or text from A to Z.
    public func sort(afterClickOn column: Int) -> Sort {
        if let sort, sort.column == column { return Sort(column: column, descending: !sort.descending) }
        return Sort(column: column, descending: columns.indices.contains(column) && columns[column].isNumeric)
    }

    /// The table as CSV, every row in the order it shows in: its numbers as a program reads them,
    /// a field holding a comma, a quote or a line break quoted, and a text a spreadsheet would run
    /// as a formula kept as text.
    public var csv: String {
        let header = columns.map { Self.csvField(Self.copiedTitle(of: $0)) }
        let lines = orderedRows.map { row in
            row.map { cell in
                switch cell {
                case .empty: ""
                case .text(let text): Self.csvField(text)
                case .number(let number): Self.plain(number)
                }
            }
        }
        return ([header] + lines).map { $0.joined(separator: ",") }.joined(separator: "\n")
    }

    /// The table as a Markdown table, every row in the order it shows in, its number columns
    /// aligned right and its numbers as a program reads them.
    public var markdown: String {
        let header = columns.map { Self.markdownCell(Self.copiedTitle(of: $0)) }
        let rule = columns.map { $0.isNumeric ? "---:" : "---" }
        let lines = orderedRows.map { row in
            row.map { cell in
                switch cell {
                case .empty: ""
                case .text(let text): Self.markdownCell(text)
                case .number(let number): Self.plain(number)
                }
            }
        }
        return ([header, rule] + lines).map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")
    }

    /// How two cells sort: the empty one last whatever the direction, numbers by value before
    /// texts, texts as the Finder sorts names.
    private static func order(_ lhs: Cell, _ rhs: Cell, descending: Bool) -> ComparisonResult {
        switch (lhs, rhs) {
        case (.empty, .empty): return .orderedSame
        case (.empty, _): return .orderedDescending
        case (_, .empty): return .orderedAscending
        default: break
        }
        return descending ? ascending(rhs, lhs) : ascending(lhs, rhs)
    }

    /// How two cells that are not empty sort from the smallest to the largest: numbers by value
    /// before texts, texts as the Finder sorts names.
    private static func ascending(_ lhs: Cell, _ rhs: Cell) -> ComparisonResult {
        switch (lhs, rhs) {
        case (.number(let left), .number(let right)):
            left < right ? .orderedAscending : left > right ? .orderedDescending : .orderedSame
        case (.text(let left), .text(let right)): left.localizedStandardCompare(right)
        case (.number, _): .orderedAscending
        default: .orderedDescending
        }
    }

    /// The header of a column in a copy, its unit after its name, as data rather than a sentence
    /// of the app.
    private static func copiedTitle(of column: Column) -> String {
        guard let unit = column.unit, !unit.isEmpty else { return column.name }
        return "\(column.name) (\(unit))"
    }

    /// A number as a program reads it, whatever the language of the reader: "18204", "0.25".
    static func plain(_ number: Double) -> String {
        number.formatted(
            FloatingPointFormatStyle<Double>(locale: Locale(identifier: "en_US_POSIX")).grouping(.never)
                .precision(.fractionLength(0...6)))
    }

    /// The characters a spreadsheet reads a formula from, at the start of a field.
    private static let formulaStarts: Set<Character> = ["=", "+", "-", "@", "\t", "\r"]

    /// A text as a field of CSV: quoted when it holds a comma, a quote or a line break, and kept as
    /// text by a leading quote when a spreadsheet would run it as a formula.
    private static func csvField(_ text: String) -> String {
        let field = text.first.map { formulaStarts.contains($0) } == true ? "'" + text : text
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// A text as a cell of a Markdown table: a pipe would end the cell, a line break the row.
    private static func markdownCell(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|").split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}

/// TableCardCommand names the commands of the table card, which the chat hands to its element.
public enum TableCardCommand {
    /// Shows every row of the table, or its first ones again.
    public static let rows = "card/table/rows"
    /// Copies the table as CSV.
    public static let copyCSV = "card/table/copy/csv"
    /// Copies the table as a Markdown table.
    public static let copyMarkdown = "card/table/copy/markdown"
    /// The commands that sort the table by a column start with it, followed by its index.
    static let sortPrefix = "card/table/sort/"

    /// The command that sorts the table by the column at index, or turns its order around.
    public static func sort(_ column: Int) -> String {
        sortPrefix + String(column)
    }

    /// The index of the column a command of `sort(_:)` names; nil for another command.
    public static func sortedColumn(of command: String) -> Int? {
        guard command.hasPrefix(sortPrefix) else { return nil }
        return Int(command.dropFirst(sortPrefix.count))
    }
}
