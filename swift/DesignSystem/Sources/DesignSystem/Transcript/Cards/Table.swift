import Foundation

#if os(macOS)
    import AppKit
    import CoreText
#endif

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
        let result: ComparisonResult
        switch (lhs, rhs) {
        case (.empty, .empty): return .orderedSame
        case (.empty, _): return .orderedDescending
        case (_, .empty): return .orderedAscending
        case (.number(let left), .number(let right)):
            result = left < right ? .orderedAscending : left > right ? .orderedDescending : .orderedSame
        case (.text(let left), .text(let right)): result = left.localizedStandardCompare(right)
        case (.number, .text): result = .orderedAscending
        case (.text, .number): result = .orderedDescending
        }
        guard descending else { return result }
        switch result {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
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

#if os(macOS)
    extension ConversationLayouts {
        /// The body of a table card, as a list of the Finder: the headers of its columns in grey
        /// over a rule, the column it is sorted by marked with a chevron, a click on a header
        /// sorting by it; then its rows apart by thin lines, a cell a line, cut when its column is
        /// too narrow, numbers on the right in figures of one width. Its first rows show until a
        /// grey line shows them all. Each column is as wide as its widest cell among every row, so
        /// nothing moves as the reader sorts or unfolds it, the room left going to its last column
        /// of text. VoiceOver reads the column it is sorted by, then a sentence per row it shows,
        /// each cell named by its column.
        public static func tableBody(_ content: TableCardContent, width: CGFloat, locale: Locale) -> RowLayout {
            let table = TableLayout(content, width: width, locale: locale)
            var result = table.layout()
            result.accessibilityLabel = table.words.spokenText(sort: content.sort)
            return result
        }

        /// The icon buttons of the header of a table card: the copy as CSV, then as Markdown.
        public static func tableHeaderButtons(locale: Locale) -> [CardHeaderButton] {
            [
                CardHeaderButton(
                    symbol: .copy, command: TableCardCommand.copyCSV,
                    label: LocalizedStringResource("Copy as CSV", table: "CardTable", bundle: #bundle).string(
                        in: locale)),
                CardHeaderButton(
                    symbol: .fileText, command: TableCardCommand.copyMarkdown,
                    label: LocalizedStringResource("Copy as Markdown", table: "CardTable", bundle: #bundle).string(
                        in: locale)),
            ]
        }
    }

    /// TableWords writes what a table says in the language of its reader: the headers of its
    /// columns, its numbers, and the rows it shows. The drawing and VoiceOver read the same words.
    private struct TableWords {
        let locale: Locale
        /// The headers of the columns, each with its unit.
        let titles: [String]
        /// The rows the card shows, in their order.
        let shownRows: [[TableCardContent.Cell]]
        /// Every row, in its order, which the columns are as wide as.
        let orderedRows: [[TableCardContent.Cell]]
        /// Whether the card hides rows behind its fold, or would once folded again.
        let folds: Bool
        private let numbers: FloatingPointFormatStyle<Double>

        init(_ content: TableCardContent, locale: Locale) {
            self.locale = locale
            titles = content.columns.map { column in
                guard let unit = column.unit, !unit.isEmpty else { return column.name }
                return LocalizedStringResource("\(column.name) (\(unit))", table: "CardTable", bundle: #bundle)
                    .string(in: locale)
            }
            orderedRows = content.orderedRows
            folds = orderedRows.count > TableCardContent.foldedRows
            shownRows =
                folds && !content.showsAllRows
                ? Array(orderedRows.prefix(TableCardContent.foldedRows)) : orderedRows
            numbers = FloatingPointFormatStyle<Double>(locale: locale).precision(.fractionLength(0...6))
        }

        /// What a cell shows; nil for an empty one, which shows nothing.
        func text(of cell: TableCardContent.Cell) -> String? {
            switch cell {
            case .empty: nil
            case .text(let text): text.isEmpty ? nil : text
            case .number(let number): numbers.format(number)
            }
        }

        /// The label of the button that sorts by the column at index.
        func sortLabel(_ index: Int) -> String {
            LocalizedStringResource("Sort by \(titles[index])", table: "CardTable", bundle: #bundle).string(in: locale)
        }

        /// What VoiceOver says of a table in place of its texts: the column it is sorted by and its
        /// direction, then a sentence per row it shows, each cell named by its column, the empty
        /// ones left out.
        func spokenText(sort: TableCardContent.Sort?) -> String {
            var lines: [String] = []
            if let sort { lines.append(sorted(sort)) }
            for row in shownRows {
                let cells = row.enumerated().map { index, cell -> String? in
                    guard let value = text(of: cell) else { return nil }
                    return LocalizedStringResource("\(titles[index]): \(value)", table: "CardTable", bundle: #bundle)
                        .string(in: locale)
                }
                lines.append(AccessibilityText.sentence(cells))
            }
            return lines.joined(separator: "\n")
        }

        /// What VoiceOver says of the order of the rows.
        private func sorted(_ sort: TableCardContent.Sort) -> String {
            let title = titles[sort.column]
            let resource =
                sort.descending
                ? LocalizedStringResource("Sorted by \(title), descending", table: "CardTable", bundle: #bundle)
                : LocalizedStringResource("Sorted by \(title), ascending", table: "CardTable", bundle: #bundle)
            return resource.string(in: locale)
        }

        /// The line of the fold: how many rows showing them all shows, or that it folds them back.
        func foldTitle(count: Int, isExpanded: Bool) -> String {
            let resource =
                isExpanded
                ? LocalizedStringResource("Show less", table: "CardTable", bundle: #bundle)
                : LocalizedStringResource("Show all \(count) rows", table: "CardTable", bundle: #bundle)
            return resource.string(in: locale)
        }
    }

    /// TableLayout lays out the body of a table card: the widths of its columns, its header, its
    /// rows and its fold.
    private struct TableLayout {
        let content: TableCardContent
        let width: CGFloat
        let words: TableWords
        /// The left edge and the width of each column.
        let lefts: [CGFloat]
        let widths: [CGFloat]

        /// The gap between two columns.
        private static var gap: CGFloat { Spacing.m }
        /// The room above and below the text of a line.
        private static var padding: CGFloat { Spacing.xxs }
        /// The room the chevron of the sorted column takes beside its header.
        private static var indicator: CGFloat { Spacing.xxs + IconSize.small.points }

        init(_ content: TableCardContent, width: CGFloat, locale: Locale) {
            self.content = content
            self.width = width
            words = TableWords(content, locale: locale)
            let count = content.columns.count
            var natural = words.titles.map { Self.measure(Self.header($0)) + Self.indicator }
            for row in words.orderedRows {
                for (index, cell) in row.enumerated() {
                    guard let text = words.text(of: cell) else { continue }
                    natural[index] = max(natural[index], Self.measure(Self.cell(text, cell, content.columns[index])))
                }
            }
            natural = natural.map { min($0, Size.tableCell) }
            let available = max(width - Self.gap * CGFloat(max(count - 1, 0)), 1)
            widths = Self.fit(natural, columns: content.columns, into: available)
            var left: CGFloat = 0
            var lefts: [CGFloat] = []
            for columnWidth in widths {
                lefts.append(left)
                left += columnWidth + Self.gap
            }
            self.lefts = lefts
        }

        func layout() -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            guard !content.columns.isEmpty else { return result }
            var top = header(into: &result)
            result.items.append(
                .fill(CGRect(x: 0, y: top, width: width, height: Spacing.hairline), radius: 0, color: .rule))
            top += Spacing.hairline
            let line = Self.lineHeight(of: .text)
            for (index, row) in words.shownRows.enumerated() {
                if index > 0 {
                    let rule = CGRect(x: 0, y: top, width: width, height: Spacing.hairline)
                    result.items.append(.fill(rule, radius: 0, color: .separator))
                    top += Spacing.hairline
                }
                result.items += cells(of: row, top: top + Self.padding, baseline: line.baseline)
                top += line.height + Self.padding * 2
            }
            if words.folds {
                let fold = Self.fold(
                    title: words.foldTitle(count: words.orderedRows.count, isExpanded: content.showsAllRows),
                    isExpanded: content.showsAllRows, width: width)
                result.append(fold.offset(down: top))
                top += fold.height
            }
            result.height = top
            return result
        }

        /// The grey line under the rows that shows them all or folds them back, a chevron before
        /// its title.
        private static func fold(title: String, isExpanded: Bool, width: CGFloat) -> RowLayout {
            let footer = FoldFooterLayout(title: title, isExpanded: isExpanded)
            let laid = footer.layout(at: .zero)
            return RowLayout(
                width: width, height: laid.frame.maxY, items: laid.items,
                hits: [
                    RowHit(
                        laid.frame, action: .command(TableCardCommand.rows), label: title, isExpanded: isExpanded)
                ])
        }

        /// Lays the headers of the columns into result, each a button that sorts by its column,
        /// and returns where the header ends.
        private func header(into result: inout RowLayout) -> CGFloat {
            let line = Self.lineHeight(of: .subtitle)
            let height = line.height + Self.padding * 2
            for (index, column) in content.columns.enumerated() {
                let left = lefts[index]
                let block = TextBlock(
                    Self.header(words.titles[index]), width: max(widths[index] - Self.indicator, 1), maximumLines: 1,
                    lineBreak: .byTruncatingTail, selectable: false)
                let textLeft = column.isNumeric ? left + widths[index] - block.size.width : left
                result.items.append(.text(block, origin: CGPoint(x: textLeft, y: Self.padding), clip: nil))
                if let sort = content.sort, sort.column == index {
                    let x =
                        column.isNumeric
                        ? textLeft - Self.indicator : textLeft + block.size.width + Spacing.xxs
                    let frame = CGRect(x: x, y: 0, width: IconSize.small.points, height: height)
                    result.items.append(
                        .symbol(
                            sort.descending ? .chevronDown : .chevronUp, frame: frame, size: .small,
                            color: .textSecondary, rotation: 0))
                }
                let frame = CGRect(
                    x: left - Spacing.xxs, y: 0, width: widths[index] + Spacing.xxs * 2, height: height)
                result.hits.append(
                    RowHit(
                        frame, action: .command(TableCardCommand.sort(index)), label: words.sortLabel(index),
                        hoverFill: .fill))
            }
            return height
        }

        /// The cells of a row whose text starts at top, on one baseline: text from the left of its
        /// column, numbers ending at its right.
        private func cells(of row: [TableCardContent.Cell], top: CGFloat, baseline: CGFloat) -> [DrawItem] {
            row.enumerated().compactMap { index, cell in
                guard let text = words.text(of: cell) else { return nil }
                let column = content.columns[index]
                let block = TextBlock(
                    Self.cell(text, cell, column), width: max(widths[index], 1), maximumLines: 1,
                    lineBreak: .byTruncatingTail)
                let left = column.isNumeric ? lefts[index] + widths[index] - block.size.width : lefts[index]
                return .text(block, origin: CGPoint(x: left, y: top + baseline - block.firstBaseline), clip: nil)
            }
        }

        /// The widths of the columns within available: as wide as their widest cell when they fit,
        /// the room left to the last column of text; otherwise the widest give up width first,
        /// down to a least width, then all of them alike.
        private static func fit(
            _ natural: [CGFloat], columns: [TableCardContent.Column], into available: CGFloat
        ) -> [CGFloat] {
            guard !natural.isEmpty else { return [] }
            let total = natural.reduce(0, +)
            if total <= available {
                var widths = natural
                if let last = columns.lastIndex(where: { !$0.isNumeric }) { widths[last] += available - total }
                return widths
            }
            var widths = natural
            let narrowest = Spacing.xl
            var excess = total - available
            while excess > 0.5 {
                let widest = widths.max() ?? 0
                let candidates = widths.indices.filter { widths[$0] >= widest - 0.5 && widths[$0] > narrowest }
                guard !candidates.isEmpty else { break }
                let next = widths.filter { $0 < widest - 0.5 }.max() ?? narrowest
                let room = min(widest - max(next, narrowest), excess / CGFloat(candidates.count))
                guard room > 0 else { break }
                for index in candidates { widths[index] -= room }
                excess -= room * CGFloat(candidates.count)
            }
            let fitted = widths.reduce(0, +)
            guard fitted > available else { return widths }
            return widths.map { $0 * available / fitted }
        }

        /// The text of a header.
        private static func header(_ title: String) -> NSAttributedString {
            NativeText.label(title, style: .subtitle, color: .textSecondary)
        }

        /// The text of a cell of column: its number in figures of one width, its text monospaced
        /// where the column says so.
        private static func cell(
            _ text: String, _ cell: TableCardContent.Cell, _ column: TableCardContent.Column
        ) -> NSAttributedString {
            if case .number = cell {
                return NSAttributedString(
                    string: text,
                    attributes: [.font: NativeFont.digits(.text), .foregroundColor: NativeColor.textPrimary.nsColor])
            }
            return NativeText.label(text, style: column.mono ? .mono : .text)
        }

        /// The width a text takes on one line, a point more so TextKit never cuts what fits.
        private static func measure(_ text: NSAttributedString) -> CGFloat {
            let line = CTLineCreateWithAttributedString(text)
            return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))) + 1
        }

        /// The height of a line of text of style and where its baseline stands, the same in every
        /// row whatever its cells hold.
        private static func lineHeight(of style: TextStyle) -> (height: CGFloat, baseline: CGFloat) {
            let block = TextBlock(NativeText.label("Ag", style: style), width: .greatestFiniteMagnitude)
            return (block.size.height, block.firstBaseline)
        }
    }
#endif
