#if os(macOS)
    import AppKit

    extension MarkdownContext {
        /// A block of code: its language and "Copy" on top, the code in a well, a long block cut
        /// to its first lines under a fade until it is unfolded.
        mutating func code(_ snippet: CodeSnippet, order: Int, width: CGFloat) -> RowLayout {
            let inset = Spacing.inset
            var result = codeHeader(snippet, order: order, width: width)
            let well = codeWell(snippet, order: order, width: width - inset * 2)
                .offset(right: inset, down: result.height + Spacing.xxs * 2)
            let wellFrame = CGRect(
                x: inset, y: result.height + Spacing.xxs * 2, width: width - inset * 2, height: well.height)
            let group = CGRect(x: 0, y: 0, width: width, height: wellFrame.maxY + inset)
            result.items.insert(.fill(group, radius: Radius.card, color: .surfaceSecondary), at: 0)
            result.items.append(.fill(wellFrame, radius: Radius.well, color: .surfaceWell))
            result.append(well)
            result.height = group.height
            return result
        }

        /// The language of a block of code and "Copy", whose height is where they end.
        private func codeHeader(_ snippet: CodeSnippet, order: Int, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let inset = Spacing.inset
            let top = inset + Spacing.xxs
            let title =
                layout.copied.contains(order)
                ? String(localized: "Copied", bundle: #bundle) : String(localized: "Copy", bundle: #bundle)
            let copy = TextBlock(
                NativeText.label(title, style: .subtitle, color: .textSecondary), width: width, selectable: false)
            var height = copy.size.height
            if let language = snippet.language {
                let label = TextBlock(
                    NativeText.label(language, style: .mono, color: .textSecondary), width: width / 2, maximumLines: 1,
                    lineBreak: .byTruncatingTail, selectable: false)
                height = max(height, label.size.height)
                result.items.append(.text(label, origin: CGPoint(x: inset + Spacing.sm, y: top), clip: nil))
            }
            let origin = CGPoint(x: width - inset - Spacing.sm - copy.size.width, y: top)
            result.items.append(.text(copy, origin: origin, clip: nil))
            result.hits.append(
                RowHit(
                    CGRect(origin: origin, size: copy.size).insetBy(dx: -Spacing.xxs, dy: -Spacing.xxs),
                    action: .copy(snippet.code, key: MarkdownLayout.copyCommand(key: layout.key, code: order)),
                    label: String(localized: "Copy the code", bundle: #bundle)))
            result.height = inset + height
            return result
        }

        /// The first lines of a folded block of code, a selection reaching their end copying the
        /// rest of the code with them: a copy takes the code the reader selected, not the fold.
        static func copyingWhole(_ shown: NSAttributedString, code: String) -> NSAttributedString {
            let full = code as NSString
            guard shown.length > 0, shown.length < full.length, code.hasPrefix(shown.string) else { return shown }
            let text = NSMutableAttributedString(attributedString: shown)
            let last = NSRange(location: shown.length - 1, length: 1)
            let copied = (shown.string as NSString).substring(with: last) + full.substring(from: shown.length)
            text.addAttribute(SelectionText.copiedAs, value: copied, range: last)
            return text
        }

        /// The code of a block in its well, folded or whole, with the line that folds it.
        private func codeWell(_ snippet: CodeSnippet, order: Int, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let codeWidth = max(width - Spacing.m * 2, 1)
            let isFolded = snippet.isFoldable && !layout.unfolded.contains(order)
            let shown = NativeText.code(
                isFolded ? snippet.foldedCode : snippet.code, spans: snippet.spans, readingSize: readingSize)
            let block = TextBlock(
                isFolded ? Self.copyingWhole(shown, code: snippet.code) : shown, width: codeWidth,
                lineBreak: .byCharWrapping)
            let codeHeight = isFolded ? min(block.size.height, Size.foldedCode) : block.size.height
            let origin = CGPoint(x: Spacing.m, y: Spacing.s)
            let clip = isFolded ? CGRect(origin: origin, size: CGSize(width: codeWidth, height: codeHeight)) : nil
            result.items.append(.text(block, origin: origin, clip: clip))
            if isFolded {
                let fade = CGRect(x: 0, y: origin.y + codeHeight - Size.fade, width: width, height: Size.fade)
                result.items.append(.fade(fade, color: .surfaceWell))
            }
            var height = Spacing.s * 2 + codeHeight
            if snippet.isFoldable {
                let footer = FoldFooterLayout(
                    title: ContentFold.title(lineCount: snippet.lineCount, isExpanded: !isFolded), isExpanded: !isFolded
                )
                let laid = footer.layout(at: CGPoint(x: origin.x, y: origin.y + codeHeight + Spacing.xxxs))
                result.items += laid.items
                let command = MarkdownLayout.foldCommand(key: layout.key, code: order)
                result.hits.append(RowHit(laid.frame, action: .command(command), label: footer.title))
                height += Spacing.xxxs + laid.frame.height
            }
            result.height = height
            return result
        }

        /// A table in a well: its header in bold over a rule, its rows apart by thin lines, each
        /// column aligned as its delimiter row says; a table wider than the message wraps its cells.
        func table(_ table: MarkdownTable, width: CGFloat, tone: NativeColor) -> RowLayout {
            let inset = Spacing.inset
            let gridInset = Spacing.xxs
            let columnCount = table.alignments.count
            guard columnCount > 0 else { return RowLayout(width: width, height: 0) }
            let cell = { (row: [AttributedString], column: Int) in
                row.indices.contains(column) ? row[column] : AttributedString()
            }
            let header = (0..<columnCount).map { column in
                NativeText.reading(
                    cell(table.header, column), style: cellStyle(table, column: column, tone: tone, bold: true))
            }
            let rows = table.rows.map { row in
                (0..<columnCount).map { column in
                    NativeText.reading(
                        cell(row, column), style: cellStyle(table, column: column, tone: tone, bold: false))
                }
            }
            let available = width - (inset + gridInset) * 2
            let widths = columnWidths([header] + rows, count: columnCount, available: available)
            var result = RowLayout(width: width, height: 0)
            let gridLeft = inset + gridInset
            var top = inset + gridInset
            for (index, texts) in ([header] + rows).enumerated() {
                if index > 0 {
                    let line = CGRect(x: gridLeft, y: top, width: available, height: Spacing.hairline)
                    result.items.append(.fill(line, radius: 0, color: index == 1 ? .rule : .separator))
                    top += Spacing.hairline
                }
                let laid = tableRow(texts, widths: widths, left: gridLeft, top: top)
                result.append(laid)
                top += laid.height
            }
            top += gridInset
            let well = CGRect(x: inset, y: inset, width: width - inset * 2, height: top - inset)
            let group = CGRect(x: 0, y: 0, width: width, height: well.maxY + inset)
            result.items.insert(
                contentsOf: [
                    .fill(group, radius: Radius.card, color: .surfaceSecondary),
                    .fill(well, radius: Radius.well, color: .surfaceWell),
                ], at: 0)
            result.height = group.height
            return result
        }

        /// The padding of a cell of a table.
        private static var cellPadding: CGSize { CGSize(width: Spacing.s, height: Spacing.xs) }

        private func cellStyle(_ table: MarkdownTable, column: Int, tone: NativeColor, bold: Bool) -> NativeText.Style {
            let alignment: NSTextAlignment =
                switch table.alignments[column] {
                case .leading: .natural
                case .center: .center
                case .trailing: .right
                }
            return NativeText.Style(
                role: .text, readingSize: readingSize, weight: bold ? .semibold : nil, color: tone, alignment: alignment
            )
        }

        /// Each column as wide as its widest cell, at most a cell wide, fitted to the width.
        private func columnWidths(_ rows: [[NSAttributedString]], count: Int, available: CGFloat) -> [CGFloat] {
            let padding = Self.cellPadding.width * 2
            var natural = [CGFloat](repeating: 0, count: count)
            for row in rows {
                for (column, text) in row.enumerated() {
                    let measured = TextBlock(text, width: Size.tableCell).usedWidth
                    natural[column] = max(natural[column], min(measured, Size.tableCell) + padding)
                }
            }
            return MarkdownLayout.fitColumns(natural, into: available, minimum: padding + Spacing.xl)
        }

        /// A row of a table, as tall as its tallest cell. TextKit aligns each cell in the width of its
        /// column.
        private func tableRow(_ texts: [NSAttributedString], widths: [CGFloat], left: CGFloat, top: CGFloat)
            -> RowLayout
        {
            let padding = Self.cellPadding
            var result = RowLayout(width: widths.reduce(0, +), height: 0)
            var cellLeft = left
            var height: CGFloat = 0
            for (column, text) in texts.enumerated() {
                let block = TextBlock(text, width: max(widths[column] - padding.width * 2, 1))
                let origin = CGPoint(x: cellLeft + padding.width, y: top + padding.height)
                result.items.append(.text(block, origin: origin, clip: nil))
                height = max(height, block.size.height)
                cellLeft += widths[column]
            }
            result.height = height + padding.height * 2
            return result
        }
    }
#endif
