import Foundation

/// The block parser: one pass over the lines, containers parsed again from their stripped lines.
/// It never fails: what it does not recognize is a paragraph.
///
/// It is more lenient than GFM where an agent writes loosely: code indented by four spaces is a
/// paragraph, since an agent indents its nested lists far more often than it writes such code; a
/// numbered item starting at any number, not only 1, ends the paragraph above it; and a list
/// marker indented less than the content of the item above, but more than its marker, nests in it,
/// as the two spaces many agents put under "1. " mean.
struct MarkdownParser {
    let isComplete: Bool
    let memo: MarkdownMemo
    private(set) var used = MarkdownMemo()

    init(isComplete: Bool, memo: MarkdownMemo) {
        self.isComplete = isComplete
        self.memo = memo
    }

    /// The blocks of the lines of a whole text, each with the lines it was parsed from: the text
    /// from its first line to its last, and whether it reached the line still being written.
    mutating func sourcedBlocks(_ lines: [Substring]) -> RenderedMarkdown {
        var blocks: [MarkdownBlock] = []
        var sources: [BlockSource?] = []
        var index = 0
        while index < lines.count {
            let start = index
            index = block(lines, at: index, isTail: true, into: &blocks)
            if blocks.count > sources.count {
                let text = lines[start].base[lines[start].startIndex..<lines[index - 1].endIndex]
                sources.append(BlockSource(text: text, isOpen: !isComplete && index == lines.count))
            }
        }
        return RenderedMarkdown(blocks: blocks, sources: sources)
    }

    /// The blocks of the given lines; `isTail` says whether their last line ends the text, the line
    /// still being written.
    mutating func blocks(_ lines: [Substring], isTail: Bool) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var index = 0
        while index < lines.count {
            index = block(lines, at: index, isTail: isTail, into: &blocks)
        }
        return blocks
    }

    /// Parses the block starting at the given line, if any, into blocks; returns the line after it.
    private mutating func block(
        _ lines: [Substring], at index: Int, isTail: Bool, into blocks: inout [MarkdownBlock]
    ) -> Int {
        let line = lines[index]
        if line.isBlank {
            return index + 1
        } else if let fence = Fence(line) {
            return code(lines, from: index, fence: fence, isTail: isTail, into: &blocks)
        } else if let heading = Heading(line) {
            blocks.append(
                .heading(level: heading.level, text: inline(heading.text, isTail: isTail && index == lines.count - 1)))
            return index + 1
        } else if line.isRule {
            blocks.append(.rule)
            return index + 1
        } else if line.quoted != nil {
            return quote(lines, from: index, isTail: isTail, into: &blocks)
        } else if let marker = ListMarker(line) {
            return list(lines, from: index, marker: marker, isTail: isTail, into: &blocks)
        } else if let columns = tableColumns(lines, at: index, isTail: isTail) {
            return table(lines, from: index, alignments: columns, isTail: isTail, into: &blocks)
        }
        return paragraph(lines, from: index, isTail: isTail, into: &blocks)
    }

    // MARK: Leaf blocks

    /// A fenced block of code. While the text is written, an open fence holds the code so far,
    /// without the line just started when it is empty or the start of the closing fence.
    private mutating func code(
        _ lines: [Substring], from start: Int, fence: Fence, isTail: Bool, into blocks: inout [MarkdownBlock]
    ) -> Int {
        var index = start + 1
        var content: [Substring] = []
        while index < lines.count, !fence.isClosed(by: lines[index]) {
            content.append(lines[index].strippingIndent(fence.indent))
            index += 1
        }
        if !isComplete, isTail, index == lines.count, index > start + 1, fence.mayClose(lines[index - 1]) {
            content.removeLast()
        }
        // The name of the language is left out while it is written, so its label and its colors
        // never pass through the names it starts with.
        let isNameWritten = !isComplete && isTail && start == lines.count - 1
        let language = isNameWritten ? nil : fence.info.split(separator: " ").first.map(String.init)
        blocks.append(.code(snippet(content.joined(separator: "\n"), language: language)))
        return min(index + 1, lines.count)
    }

    private mutating func paragraph(
        _ lines: [Substring], from start: Int, isTail: Bool, into blocks: inout [MarkdownBlock]
    ) -> Int {
        var index = start + 1
        var level: Int?
        while index < lines.count {
            let line = lines[index]
            if let underline = line.setextLevel {
                level = underline
                break
            }
            if line.isBlank || interrupts(line, at: index, of: lines, isTail: isTail) { break }
            index += 1
        }
        let text = lines[start..<index].map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        if let level {
            blocks.append(.heading(level: level, text: inline(text, isTail: false)))
            return index + 1
        }
        let parsed = inline(text, isTail: isTail && index == lines.count)
        if !parsed.characters.isEmpty { blocks.append(.paragraph(parsed)) }
        return index
    }

    /// Whether a line ends the paragraph above it by starting another block. A lone list marker
    /// ends it only while it is being written, when it most likely starts an item.
    private func interrupts(_ line: Substring, at index: Int, of lines: [Substring], isTail: Bool) -> Bool {
        if Fence(line) != nil || Heading(line) != nil || line.isRule || line.quoted != nil { return true }
        if let marker = ListMarker(line) {
            return !marker.content.isBlank || (!isComplete && isTail && index == lines.count - 1)
        }
        return tableColumns(lines, at: index, isTail: isTail) != nil
    }

    // MARK: Containers

    private mutating func quote(_ lines: [Substring], from start: Int, isTail: Bool, into blocks: inout [MarkdownBlock])
        -> Int
    {
        var index = start
        var content: [Substring] = []
        while index < lines.count {
            let line = lines[index]
            if let quoted = line.quoted {
                content.append(quoted)
            } else if !line.isBlank, content.last?.isBlank == false, !startsBlock(line) {
                content.append(line)
            } else {
                break
            }
            index += 1
        }
        blocks.append(.quote(self.blocks(content, isTail: isTail && index == lines.count)))
        return index
    }

    private mutating func list(
        _ lines: [Substring], from start: Int, marker first: ListMarker, isTail: Bool,
        into blocks: inout [MarkdownBlock]
    ) -> Int {
        var items: [MarkdownListItem] = []
        var marker = first
        var index = start
        while true {
            let end = itemEnd(lines, from: index, marker: marker)
            let content =
                [marker.content]
                + lines[(index + 1)..<end].map { $0.strippingIndent(min($0.indentWidth, marker.contentIndent)) }
            items.append(item(content, isTail: isTail && end == lines.count))
            var next = end
            while next < lines.count, lines[next].isBlank { next += 1 }
            guard next < lines.count, !lines[next].isRule, let following = ListMarker(lines[next]),
                following.indent < marker.contentIndent, following.delimiter == first.delimiter
            else {
                blocks.append(.list(MarkdownList(start: first.number, items: items)))
                return end
            }
            marker = following
            index = next
        }
    }

    /// Where the item opened by the marker at the given line ends: its lines are those indented to
    /// its content, a nested list indented less, and the lazy lines that carry on its text.
    private func itemEnd(_ lines: [Substring], from start: Int, marker: ListMarker) -> Int {
        var index = start + 1
        var carriesText = !marker.content.isBlank
        while index < lines.count {
            let line = lines[index]
            let indent = line.indentWidth
            if line.isBlank {
                var next = index
                while next < lines.count, lines[next].isBlank { next += 1 }
                guard next < lines.count, lines[next].indentWidth >= marker.contentIndent else { return index }
                index = next
                carriesText = false
            } else if indent >= marker.contentIndent || (indent > marker.indent && ListMarker(line) != nil) {
                index += 1
                carriesText = true
            } else if carriesText, !startsBlock(line) {
                index += 1
            } else {
                return index
            }
        }
        return index
    }

    /// An item from its lines, the marker cut: a box first makes it a task. While the text is
    /// written, the start of a box is hidden until it is whole, since it may still become a link.
    private mutating func item(_ content: [Substring], isTail: Bool) -> MarkdownListItem {
        var lines = content
        var isChecked: Bool?
        let first = lines[0]
        if first.count >= 3, first.hasPrefix("["), ["[ ]", "[x]", "[X]"].contains(first.prefix(3)),
            first.count == 3 || first.dropFirst(3).first?.isWhitespace == true
        {
            isChecked = first.prefix(3) != "[ ]"
            lines[0] = first.dropFirst(3).drop { $0 == " " }
        } else if !isComplete, isTail, lines.count == 1, ["[", "[ ", "[x", "[X"].contains(first) {
            lines[0] = first.dropFirst(first.count)
        }
        return MarkdownListItem(isChecked: isChecked, blocks: blocks(lines, isTail: isTail))
    }

    // MARK: Tables

    /// The alignments of the columns of the table starting at the given line, nil if none starts
    /// there. While the text is written, a first line of cells is a table already, its delimiter
    /// row read as far as it came.
    private func tableColumns(_ lines: [Substring], at index: Int, isTail: Bool) -> [MarkdownAlignment]? {
        let header = lines[index]
        guard header.contains("|") else { return nil }
        let count = Table.cells(header).count
        let growing = !isComplete && isTail
        if index + 1 < lines.count, let alignments = Table.delimiter(lines[index + 1]), alignments.count == count {
            return alignments
        }
        guard growing, header.trimmingCharacters(in: .whitespaces).hasPrefix("|") else { return nil }
        if index == lines.count - 1 {
            return Array(repeating: .leading, count: count)
        }
        if index + 1 == lines.count - 1, let partial = Table.partialDelimiter(lines[index + 1]) {
            return (0..<count).map { $0 < partial.count ? partial[$0] : .leading }
        }
        return nil
    }

    private mutating func table(
        _ lines: [Substring], from start: Int, alignments: [MarkdownAlignment], isTail: Bool,
        into blocks: inout [MarkdownBlock]
    ) -> Int {
        let last = lines.count - 1
        let header = cells(lines[start], count: alignments.count, isTail: isTail && start == last)
        var rows: [[AttributedString]] = []
        var index = min(start + 2, lines.count)
        while index < lines.count, !lines[index].isBlank, !startsBlock(lines[index]) {
            rows.append(cells(lines[index], count: alignments.count, isTail: isTail && index == last))
            index += 1
        }
        blocks.append(.table(MarkdownTable(alignments: alignments, header: header, rows: rows)))
        return index
    }

    /// The cells of a row, as many as the columns: missing ones are empty, extra ones dropped.
    private mutating func cells(_ line: Substring, count: Int, isTail: Bool) -> [AttributedString] {
        let texts = Table.cells(line)
        return (0..<count).map { column in
            guard column < texts.count else { return AttributedString() }
            let text = texts[column].replacingOccurrences(of: "\\|", with: "|")
            return inline(text, isTail: isTail && column == texts.count - 1)
        }
    }

    // MARK: Memo

    private mutating func inline(_ text: String, isTail: Bool) -> AttributedString {
        let key = InlineKey(text: text, isComplete: isComplete || !isTail)
        if let parsed = used.inline[key] ?? memo.inline[key] {
            used.inline[key] = parsed
            return parsed
        }
        let parsed = InlineMarkdown.parse(text, isComplete: key.isComplete)
        used.inline[key] = parsed
        return parsed
    }

    private mutating func snippet(_ code: String, language: String?) -> CodeSnippet {
        let previous = memo.code.first { $0.language == language && code.utf8.starts(with: $0.code.utf8) }
        let snippet =
            previous?.code == code
            ? previous ?? CodeSnippet(code, language: language)
            : CodeSnippet(code, language: language, extending: previous)
        used.code.append(snippet)
        return snippet
    }

    private func startsBlock(_ line: Substring) -> Bool {
        Fence(line) != nil || Heading(line) != nil || line.isRule || line.quoted != nil || ListMarker(line) != nil
    }
}
