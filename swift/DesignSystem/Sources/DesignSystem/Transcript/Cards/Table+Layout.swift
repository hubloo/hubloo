import Foundation

#if os(macOS)
    import AppKit
    import CoreText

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
                    let chevronLeft =
                        column.isNumeric
                        ? textLeft - Self.indicator : textLeft + block.size.width + Spacing.xxs
                    let frame = CGRect(x: chevronLeft, y: 0, width: IconSize.small.points, height: height)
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
