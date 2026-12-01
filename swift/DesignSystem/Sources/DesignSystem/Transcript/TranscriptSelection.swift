#if os(macOS)
    import AppKit

    /// TranscriptPoint is a place in the text of the conversation: a row by its id, which stays
    /// the same as rows come above or below it, one of the texts the reader selects in that row,
    /// by its order, and an offset in that text, in UTF-16 units.
    public struct TranscriptPoint: Hashable, Sendable {
        public var rowID: String
        public var block: Int
        public var offset: Int

        public init(rowID: String, block: Int, offset: Int) {
            self.rowID = rowID
            self.block = block
            self.offset = offset
        }
    }

    /// TranscriptSelection runs from where the reader pressed, its anchor, to where they are, its
    /// focus, across as many rows as lie between them.
    public struct TranscriptSelection: Hashable, Sendable {
        public var anchor: TranscriptPoint
        public var focus: TranscriptPoint

        public init(anchor: TranscriptPoint, focus: TranscriptPoint) {
            self.anchor = anchor
            self.focus = focus
        }

        /// The ends of the selection in reading order, the rows ordered by index; nil when a row
        /// of it is no longer in the conversation.
        public func ordered(index: (String) -> Int?) -> (start: TranscriptPoint, end: TranscriptPoint)? {
            guard let anchorRow = index(anchor.rowID), let focusRow = index(focus.rowID) else { return nil }
            let anchorKey = (anchorRow, anchor.block, anchor.offset)
            let focusKey = (focusRow, focus.block, focus.offset)
            return anchorKey <= focusKey ? (anchor, focus) : (focus, anchor)
        }
    }

    /// SelectionPiece is what a copy reads of a text the reader selects: its characters, the
    /// height its lines span in the row, and the runs it copies otherwise than it shows. It holds
    /// no view nor TextKit object, so a long selection is copied away from the main thread.
    public struct SelectionPiece: @unchecked Sendable {
        /// The characters of the text; immutable, so read on any thread.
        let string: NSString
        let top: CGFloat
        let bottom: CGFloat
        /// The runs copied as another string, as the sign of a line of a diff.
        let copies: [(range: NSRange, text: String)]

        var length: Int { string.length }

        init(_ block: TextBlock, origin: CGPoint) {
            string = NSString(string: block.text.string)
            top = origin.y
            bottom = origin.y + block.size.height
            var copies: [(range: NSRange, text: String)] = []
            block.text.enumerateAttribute(
                SelectionText.copiedAs, in: NSRange(location: 0, length: block.length)
            ) { value, range, _ in
                if let text = value as? String { copies.append((range, text)) }
            }
            self.copies = copies
        }

        /// The part of the text in range, as a copy takes it.
        func copied(_ range: NSRange) -> String {
            guard copies.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) else {
                return string.substring(with: range)
            }
            var result = ""
            var cursor = range.location
            for copy in copies {
                let shared = NSIntersectionRange(copy.range, range)
                guard shared.length > 0 else { continue }
                result += string.substring(with: NSRange(location: cursor, length: shared.location - cursor))
                result += copy.text
                cursor = NSMaxRange(shared)
            }
            return result + string.substring(with: NSRange(location: cursor, length: NSMaxRange(range) - cursor))
        }

        /// Whether the piece stands on the line of another, as the cells of a row of a table.
        func sharesLine(with other: SelectionPiece) -> Bool {
            top < other.bottom - 1 && other.top < bottom - 1
        }
    }

    /// SelectionText reads the selection of the conversation in the layouts of its rows: what the
    /// reader can select in a row, where a point falls, what a row draws selected, and the text a
    /// copy takes.
    public enum SelectionText {
        /// The attribute of a run that a copy takes as another string, its value.
        public static let copiedAs = NSAttributedString.Key("hubloo.copiedAs")

        /// The texts the reader selects in a row, in reading order, where they stand in it.
        public static func blocks(of layout: RowLayout) -> [(block: TextBlock, origin: CGPoint)] {
            layout.texts.filter(\.block.isSelectable)
        }

        /// The texts the reader selects in a row, as a copy reads them.
        public static func pieces(of layout: RowLayout) -> [SelectionPiece] {
            blocks(of: layout).map { SelectionPiece($0.block, origin: $0.origin) }
        }

        /// The text and offset under a point of a row: the text the point lies in, or the nearest
        /// one on its line, or the start of the next text below, or the end of the last above.
        public static func point(in layout: RowLayout, at point: CGPoint) -> (block: Int, offset: Int)? {
            let blocks = blocks(of: layout)
            guard !blocks.isEmpty else { return nil }
            let onLine = blocks.indices.filter { index in
                let top = blocks[index].origin.y
                return point.y >= top && point.y < top + blocks[index].block.size.height
            }
            if let index = onLine.min(by: { distance(point.x, blocks[$0]) < distance(point.x, blocks[$1]) }) {
                let (block, origin) = blocks[index]
                let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
                return (index, block.characterIndex(at: local))
            }
            if let below = blocks.indices.first(where: { blocks[$0].origin.y > point.y }) {
                return (below, 0)
            }
            let last = blocks.indices.last { blocks[$0].origin.y <= point.y } ?? blocks.count - 1
            return (last, blocks[last].block.length)
        }

        private static func distance(_ horizontal: CGFloat, _ item: (block: TextBlock, origin: CGPoint)) -> CGFloat {
            let left = item.origin.x
            let right = left + item.block.size.width
            return horizontal < left ? left - horizontal : horizontal > right ? horizontal - right : 0
        }

        /// The range selected in each text of the row at index, by the order of the text.
        public static func ranges(
            of selection: TranscriptSelection, row: String, at index: Int, layout: RowLayout,
            rowIndex: (String) -> Int?
        ) -> [Int: NSRange] {
            ranges(of: selection, at: index, lengths: blocks(of: layout).map(\.block.length), rowIndex: rowIndex)
                .filter { $0.value.length > 0 }
        }

        /// The range selected in each text of the row at index, given the lengths of its texts; an
        /// empty text within the selection, as an empty cell of a table, has an empty range.
        static func ranges(
            of selection: TranscriptSelection, at index: Int, lengths: [Int], rowIndex: (String) -> Int?
        ) -> [Int: NSRange] {
            guard let (start, end) = selection.ordered(index: rowIndex),
                let startRow = rowIndex(start.rowID), let endRow = rowIndex(end.rowID),
                index >= startRow, index <= endRow
            else { return [:] }
            var ranges: [Int: NSRange] = [:]
            for (order, length) in lengths.enumerated() {
                let afterStart = index > startRow || order > start.block
                let beforeEnd = index < endRow || order < end.block
                if length == 0 {
                    if afterStart && beforeEnd { ranges[order] = NSRange(location: 0, length: 0) }
                    continue
                }
                let from =
                    index == startRow ? (order < start.block ? length : order == start.block ? start.offset : 0) : 0
                let until =
                    index == endRow ? (order > end.block ? 0 : order == end.block ? end.offset : length) : length
                let lower = min(max(from, 0), length)
                let upper = min(max(until, 0), length)
                if upper > lower { ranges[order] = NSRange(location: lower, length: upper - lower) }
            }
            return ranges
        }

        /// The text of the selection: the selected part of each text, a tab between texts on one
        /// line (the cells of a table), a line between the lines of a table, a blank line between
        /// other texts and between rows.
        public static func text(
            of selection: TranscriptSelection, rows: [String], layout: (String) -> RowLayout?
        ) -> String {
            text(of: selection, rows: rows, pieces: { layout($0).map(pieces(of:)) })
        }

        /// The text of the selection, read from the pieces of each row.
        public static func text(
            of selection: TranscriptSelection, rows: [String], pieces: (String) -> [SelectionPiece]?
        ) -> String {
            let positions = Dictionary(rows.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            let rowIndex = { (id: String) in positions[id] }
            guard let (start, end) = selection.ordered(index: rowIndex),
                let startRow = rowIndex(start.rowID), let endRow = rowIndex(end.rowID)
            else { return "" }
            var result = ""
            for index in startRow...endRow {
                guard let items = pieces(rows[index]) else { continue }
                let ranges = ranges(of: selection, at: index, lengths: items.map(\.length), rowIndex: rowIndex)
                guard !ranges.isEmpty else { continue }
                if !result.isEmpty { result += "\n\n" }
                result += text(of: items, ranges: ranges)
            }
            return result
        }

        /// The text of the selection within the row at index alone.
        public static func text(
            of selection: TranscriptSelection, at index: Int, layout: RowLayout, rowIndex: (String) -> Int?
        ) -> String {
            let items = pieces(of: layout)
            return text(
                of: items, ranges: ranges(of: selection, at: index, lengths: items.map(\.length), rowIndex: rowIndex))
        }

        /// The parts of the texts of a row in ranges, by the order of the text.
        public static func text(of layout: RowLayout, ranges: [Int: NSRange]) -> String {
            text(of: pieces(of: layout), ranges: ranges)
        }

        /// The selected parts of the texts of a row, apart as their places in the row set them.
        private static func text(of items: [SelectionPiece], ranges: [Int: NSRange]) -> String {
            var result = ""
            var previous: SelectionPiece?
            var lineHasCells = false
            for order in items.indices {
                guard let range = ranges[order] else { continue }
                let item = items[order]
                let startsCells = items.indices.contains(order + 1) && items[order + 1].sharesLine(with: item)
                if let before = previous, item.sharesLine(with: before) {
                    result += "\t"
                } else {
                    // The lines of a table follow each other; a blank line sets it apart.
                    if previous != nil { result += lineHasCells && startsCells ? "\n" : "\n\n" }
                    lineHasCells = startsCells
                }
                result += item.copied(range)
                previous = item
            }
            return result
        }

        /// The selection of every text of the given rows.
        public static func all(rows: [String], layout: (String) -> RowLayout?) -> TranscriptSelection? {
            guard let first = rows.first(where: { layout($0).map { !blocks(of: $0).isEmpty } ?? false }),
                let last = rows.last(where: { layout($0).map { !blocks(of: $0).isEmpty } ?? false }),
                let lastLayout = layout(last)
            else { return nil }
            let lastBlocks = blocks(of: lastLayout)
            return TranscriptSelection(
                anchor: TranscriptPoint(rowID: first, block: 0, offset: 0),
                focus: TranscriptPoint(
                    rowID: last, block: lastBlocks.count - 1, offset: lastBlocks[lastBlocks.count - 1].block.length))
        }
    }
#endif
