import AppKit
import DesignSystem

/// The selection of the text of the conversation. It names its ends by the id of their row, so
/// it stays on its text as rows come above, rows are recycled out of view, or the agent writes;
/// it is drawn from the layouts of the rows, and copied from them, never from views.
extension TranscriptTableController: TranscriptSelector {
    var hasSelection: Bool {
        guard let selection else { return false }
        return selection.anchor != selection.focus
    }

    func beginSelection(at point: CGPoint, clickCount: Int, extending: Bool) {
        guard let place = transcriptPoint(at: point) else {
            setSelection(nil)
            return
        }
        if extending, var selection {
            selection.focus = place
            setSelection(selection)
            return
        }
        switch clickCount {
        case 2: setSelection(word(at: place) ?? TranscriptSelection(anchor: place, focus: place))
        case 3...: setSelection(block(at: place))
        default: setSelection(TranscriptSelection(anchor: place, focus: place))
        }
    }

    func extendSelection(to point: CGPoint) {
        guard var selection, let place = transcriptPoint(at: point) else { return }
        selection.focus = place
        setSelection(selection)
    }

    func endSelection(at point: CGPoint, clickCount: Int, moved: Bool) {
        if !moved, clickCount == 1, !hasSelection {
            setSelection(nil)
            if let url = link(at: point) { openLink(url) }
        }
    }

    /// Copies the text selected. The main thread reads the rows near the view, whose layouts it
    /// keeps, and leaves the others to the background: the pasteboard holds the promise of the
    /// text at once.
    func copySelection() {
        guard hasSelection, let selection, let (start, end) = selection.ordered(index: rowIndex(of:)),
            let first = rowIndex(of: start.rowID), let last = rowIndex(of: end.rowID)
        else { return }
        var kept: [String: [SelectionPiece]] = [:]
        for (id, entry) in cache.kept where infos[id]?.version == entry.version {
            guard let index = rowIndex(of: id), index >= first, index <= last else { continue }
            kept[id] = SelectionText.pieces(of: entry.layout)
        }
        let ids = document.ids
        let infos = infos
        let context = RowContext.background(
            width: width, readingSize: readingSize, zoom: zoom, bubbleSpan: bubbleSpan)
        let copied = CopiedText()
        Task.detached(priority: .userInitiated) {
            // The rows far from the view are laid out again on every core: a paste that comes
            // meanwhile waits the shortest.
            let selected = Array(ids[first...last])
            let pieces = PieceResults(count: selected.count)
            let threads = max(1, min(selected.count, ProcessInfo.processInfo.activeProcessorCount))
            DispatchQueue.concurrentPerform(iterations: threads) { thread in
                for index in stride(from: thread, to: selected.count, by: threads) {
                    let id = selected[index]
                    let read =
                        kept[id]
                        ?? infos[id].map {
                            SelectionText.pieces(of: NativeRows.layout($0.row, state: $0.state, in: context))
                        }
                    if let read { pieces.set(read, at: index) }
                }
            }
            let byID = Dictionary(zip(selected, pieces.all), uniquingKeysWith: { first, _ in first })
            copied.finish(SelectionText.text(of: selection, rows: selected) { byID[$0] ?? nil })
        }
        copyText(copied)
    }

    /// Lets go of the selection, if there is one; whether there was.
    func clearSelection() -> Bool {
        // A selection without text, after a click on an empty spot, lets Escape go on.
        guard hasSelection else {
            selection = nil
            return false
        }
        setSelection(nil)
        return true
    }

    /// Selects every text of the rows the conversation holds: those of the pages loaded, not of
    /// the older ones still on the service, which a selection never brings.
    func selectAllText() {
        setSelection(SelectionText.all(rows: rows.map(\.id), layout: { self.selectionLayout(of: $0) }))
    }

    /// The text selected, as a copy takes it.
    var selectedText: String {
        guard let selection else { return "" }
        return SelectionText.text(of: selection, rows: rows.map(\.id), layout: { self.selectionLayout(of: $0) })
    }

    /// The text selected in the row of id alone, as VoiceOver reads it on that row.
    func selectedText(inRow id: String) -> String? {
        guard hasSelection, let selection, let index = rowIndex(of: id), let laid = selectionLayout(of: id) else {
            return nil
        }
        let text = SelectionText.text(of: selection, at: index, layout: laid, rowIndex: rowIndex(of:))
        return text.isEmpty ? nil : text
    }

    /// Selects, and draws the selection on the rows in view.
    func setSelection(_ selection: TranscriptSelection?) {
        self.selection = selection
        for (id, canvas) in document.canvasesInUse { canvas.selectedRanges = selectedRanges(of: id) }
    }

    /// The ranges the row of id draws selected.
    func selectedRanges(of id: String) -> [Int: NSRange] {
        guard let selection, let laid = selectionLayout(of: id), let index = rowIndex(of: id) else { return [:] }
        return SelectionText.ranges(of: selection, row: id, at: index, layout: laid, rowIndex: rowIndex(of:))
    }

    /// Lets go of a selection whose row left the conversation.
    func keepSelectionValid() {
        guard let selection, rowIndex(of: selection.anchor.rowID) == nil || rowIndex(of: selection.focus.rowID) == nil
        else { return }
        setSelection(nil)
    }

    /// How many rows the place of a point looks through, above and below, for a text.
    static let placeSearch = 50

    /// The layout of a row the selection reads: the one kept, or one laid out on the spot for a row
    /// far from the view, whose layout the conversation let go.
    func selectionLayout(of id: String) -> RowLayout? {
        if let kept = layout(of: id) { return kept }
        guard let info = infos[id] else { return nil }
        return NativeRows.layout(
            info.row, state: info.state,
            in: .background(width: width, readingSize: readingSize, zoom: zoom, bubbleSpan: bubbleSpan))
    }

    private func rowIndex(of id: String) -> Int? {
        document.index(of: id)
    }

    /// The place of the text under a point of the document: in the row under it, or the start of
    /// the next row holding text below it, or the end of the last one above it.
    func transcriptPoint(at point: CGPoint) -> TranscriptPoint? {
        guard let index = document.index(at: max(point.y, 0)), rows.indices.contains(index) else { return nil }
        if let place = place(in: index, at: point) { return place }
        for below in (index + 1)..<min(index + 1 + Self.placeSearch, rows.count) {
            if let laid = selectionLayout(of: rows[below].id), !SelectionText.blocks(of: laid).isEmpty {
                return TranscriptPoint(rowID: rows[below].id, block: 0, offset: 0)
            }
        }
        for above in stride(from: index - 1, through: max(index - Self.placeSearch, 0), by: -1) {
            guard let laid = selectionLayout(of: rows[above].id) else { continue }
            let blocks = SelectionText.blocks(of: laid)
            if let last = blocks.last {
                return TranscriptPoint(rowID: rows[above].id, block: blocks.count - 1, offset: last.block.length)
            }
        }
        return nil
    }

    private func place(in index: Int, at point: CGPoint) -> TranscriptPoint? {
        guard let laid = selectionLayout(of: rows[index].id),
            let found = SelectionText.point(in: laid, at: local(point, in: index, width: laid.width))
        else { return nil }
        return TranscriptPoint(rowID: rows[index].id, block: found.block, offset: found.offset)
    }

    /// A point of the document in the coordinates of the layout of the row at index, which stands
    /// centered in the document.
    private func local(_ point: CGPoint, in index: Int, width: CGFloat) -> CGPoint {
        let left = max(0, ((document.bounds.width - width) / 2).rounded(.down))
        return CGPoint(x: point.x - left, y: point.y - document.offsets[index])
    }

    private func text(at place: TranscriptPoint) -> TextBlock? {
        guard let laid = selectionLayout(of: place.rowID) else { return nil }
        let blocks = SelectionText.blocks(of: laid)
        return blocks.indices.contains(place.block) ? blocks[place.block].block : nil
    }

    /// The word around a place, as a double click selects it.
    private func word(at place: TranscriptPoint) -> TranscriptSelection? {
        guard let block = text(at: place), block.length > 0 else { return nil }
        let range = block.text.doubleClick(at: min(place.offset, block.length - 1))
        var start = place
        var end = place
        start.offset = range.location
        end.offset = NSMaxRange(range)
        return TranscriptSelection(anchor: start, focus: end)
    }

    /// The whole text of a place, as a triple click selects it.
    private func block(at place: TranscriptPoint) -> TranscriptSelection {
        var start = place
        var end = place
        start.offset = 0
        end.offset = text(at: place)?.length ?? place.offset
        return TranscriptSelection(anchor: start, focus: end)
    }

    /// The link of the text under a point of the document, where the text shows: a folded text
    /// hides its links below its fold.
    private func link(at point: CGPoint) -> URL? {
        guard let index = document.index(at: max(point.y, 0)), rows.indices.contains(index),
            let laid = selectionLayout(of: rows[index].id)
        else { return nil }
        let inRow = local(point, in: index, width: laid.width)
        for item in laid.items {
            guard case .text(let block, let origin, _) = item, item.frame.contains(inRow) else { continue }
            if let url = block.link(at: CGPoint(x: inRow.x - origin.x, y: inRow.y - origin.y)) { return url }
        }
        return nil
    }
}

/// PieceResults collects what a copy reads of each row, each written by one thread at its index.
final class PieceResults: @unchecked Sendable {
    private var slots: [[SelectionPiece]?]
    private let lock = NSLock()

    init(count: Int) {
        slots = Array(repeating: nil, count: count)
    }

    func set(_ pieces: [SelectionPiece], at index: Int) {
        lock.withLock { slots[index] = pieces }
    }

    var all: [[SelectionPiece]?] {
        lock.withLock { slots }
    }
}
