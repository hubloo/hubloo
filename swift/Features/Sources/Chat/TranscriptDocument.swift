import AppKit
import DesignSystem

/// TranscriptSelector selects the text of the conversation for its document, from points of the
/// document.
@MainActor
protocol TranscriptSelector: AnyObject {
    var hasSelection: Bool { get }
    func beginSelection(at point: CGPoint, clickCount: Int, extending: Bool)
    func extendSelection(to point: CGPoint)
    func endSelection(at point: CGPoint, clickCount: Int, moved: Bool)
    func copySelection()
    func selectAllText()
    func clearSelection() -> Bool
    func selectedText(inRow id: String) -> String?
}

/// TranscriptDocument is the tall view the scroll view of the conversation scrolls: it places each
/// row at the sum of the heights above it, which it knows exactly, and holds a canvas only for the
/// rows in view and a screen around them. A scroll moves the layers of those canvases and, as a row
/// comes within a screen of the view, puts a canvas back in use for it: nothing is laid out, and the
/// row is drawn before it shows. A canvas follows its row, by id, as rows come above it.
@MainActor
final class TranscriptDocument: NSView {
    /// The rows held around the view, as a share of its height on each side.
    static let overscan: CGFloat = 1

    /// What configures the canvas of a row as it comes into use, by the index of the row.
    var configure: ((RowCanvas, Int) -> Void)?
    /// What Escape does in the conversation; false lets the key go on.
    var onEscape: (() -> Bool)?
    /// The controller that keeps the document in step with the conversation.
    weak var controller: TranscriptTableController?
    /// What follows a scroll the reader asked with the keys, by how far it went.
    var onReaderScroll: ((CGFloat) -> Void)?

    private(set) var ids: [String] = []
    private(set) var heights: [CGFloat] = []
    /// The top of each row, and the height of all of them past the last.
    private(set) var offsets: [CGFloat] = [0]
    private var positions: [String: Int] = [:]
    private var canvases: [String: RowCanvas] = [:]
    private var spare: [RowCanvas] = []

    override var isFlipped: Bool { true }

    /// The number of rows.
    var count: Int { heights.count }

    /// The height of all the rows.
    var totalHeight: CGFloat { offsets.last ?? 0 }

    /// Takes every row and its height. The canvases of rows still there keep their drawing, each
    /// configured again for where its row now stands.
    func setRows(_ ids: [String], heights: [CGFloat]) {
        self.ids = ids
        self.heights = heights
        positions = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        offsets = [CGFloat](repeating: 0, count: heights.count + 1)
        for index in heights.indices { offsets[index + 1] = offsets[index] + heights[index] }
        placeCanvases(from: 0)
    }

    /// Appends rows below the others: nothing above them moves.
    func append(_ ids: [String], heights: [CGFloat]) {
        for (id, height) in zip(ids, heights) {
            positions[id] = self.ids.count
            self.ids.append(id)
            self.heights.append(height)
            offsets.append((offsets.last ?? 0) + height)
        }
        placeCanvases(from: max(self.ids.count - ids.count - 1, 0))
    }

    /// Inserts rows at an index: only the rows below them move.
    func insert(_ ids: [String], heights: [CGFloat], at index: Int) {
        self.ids.insert(contentsOf: ids, at: index)
        self.heights.insert(contentsOf: heights, at: index)
        offsets.insert(contentsOf: [CGFloat](repeating: 0, count: ids.count), at: index + 1)
        for position in index..<self.ids.count {
            positions[self.ids[position]] = position
            offsets[position + 1] = offsets[position] + self.heights[position]
        }
        placeCanvases(from: index)
    }

    /// Changes the height of a row: only the rows below it move.
    func setHeight(_ height: CGFloat, at index: Int) {
        setHeights([(index, height)])
    }

    /// Changes the heights of rows, moving the rows from the first of them down.
    func setHeights(_ changes: [(Int, CGFloat)]) {
        let valid = changes.filter { heights.indices.contains($0.0) && heights[$0.0] != $0.1 }
        guard let first = valid.map(\.0).min() else { return }
        for (index, height) in valid { heights[index] = height }
        for index in first..<heights.count { offsets[index + 1] = offsets[index] + heights[index] }
        placeCanvases(from: first)
    }

    /// Sizes the document and moves the canvases of the rows from index down to their place, each
    /// configured for the row it holds.
    private func placeCanvases(from index: Int) {
        let size = CGSize(width: superview?.bounds.width ?? frame.width, height: totalHeight)
        if frame.size != size { setFrameSize(size) }
        for (id, canvas) in canvases {
            guard let position = positions[id] else {
                canvases[id] = nil
                retire(canvas)
                continue
            }
            guard position >= index else { continue }
            let frame = frame(of: position)
            if canvas.frame != frame { canvas.frame = frame }
            configure?(canvas, position)
        }
        tile()
    }

    /// The index of the row of id.
    func index(of id: String) -> Int? {
        positions[id]
    }

    /// The frame of a row.
    func frame(of index: Int) -> CGRect {
        CGRect(x: 0, y: offsets[index], width: bounds.width, height: heights[index])
    }

    /// The row at a height, the last one past the bottom.
    func index(at top: CGFloat) -> Int? {
        guard !heights.isEmpty else { return nil }
        // The last row whose top is at or above top.
        var low = 0
        var high = heights.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if offsets[middle] <= top { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// The rows a rectangle crosses.
    func indices(in rect: CGRect) -> Range<Int> {
        guard let first = index(at: max(rect.minY, 0)), let last = index(at: max(rect.maxY, 0)) else { return 0..<0 }
        return first..<(last + 1)
    }

    /// The canvas of a row, when it is in use.
    func canvas(at index: Int) -> RowCanvas? {
        ids.indices.contains(index) ? canvases[ids[index]] : nil
    }

    /// The canvases in use, by the id of their row.
    var canvasesInUse: [String: RowCanvas] { canvases }

    /// Configures again the canvas of a row in use.
    func reconfigure(_ index: Int) {
        guard let canvas = canvas(at: index) else { return }
        configure?(canvas, index)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        for (id, canvas) in canvases {
            guard let index = positions[id] else { continue }
            canvas.frame = frame(of: index)
        }
    }

    /// Whether changes of the rows leave their tiling to the end of a batch.
    private var isBatching = false

    /// Changes the rows and moves the view, then tiles the rows once, where the view ends up: rows
    /// coming or growing above the view move the rows the reader sees, and tiling at the place the
    /// view leaves would take back their canvases, then draw them again once the view comes back.
    func batch(_ changes: () -> Void) {
        guard !isBatching else { return changes() }
        isBatching = true
        changes()
        isBatching = false
        tile()
    }

    /// Puts a canvas on each row in view or within a screen of it, and takes back the others; each
    /// canvas keeps the bands of its row in that reach alone.
    func tile() {
        guard !isBatching else { return }
        let visible = enclosingScrollView?.contentView.bounds ?? visibleRect
        let reach = visible.insetBy(dx: 0, dy: -visible.height * Self.overscan)
        let wanted = indices(in: reach)
        var keep: Set<String> = []
        for index in wanted { keep.insert(ids[index]) }
        for (id, canvas) in canvases where !keep.contains(id) {
            canvases[id] = nil
            retire(canvas)
        }
        for index in wanted where canvases[ids[index]] == nil {
            let canvas = spare.popLast() ?? makeCanvas()
            canvas.isHidden = false
            canvas.frame = frame(of: index)
            canvases[ids[index]] = canvas
            configure?(canvas, index)
        }
        for canvas in canvases.values {
            canvas.inView = visible.offsetBy(dx: -canvas.frame.minX, dy: -canvas.frame.minY)
            canvas.reach = reach.offsetBy(dx: -canvas.frame.minX, dy: -canvas.frame.minY)
        }
    }

    private func retire(_ canvas: RowCanvas) {
        canvas.isHidden = true
        canvas.rowLayout = .empty(width: 0)
        canvas.layoutVersion = -1
        spare.append(canvas)
    }

    private func makeCanvas() -> RowCanvas {
        let canvas = RowCanvas(frame: .zero)
        addSubview(canvas)
        return canvas
    }

    // MARK: - Pointer

    private var tracking: NSTrackingArea?
    private weak var hovered: RowCanvas?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let canvas = index(at: max(point.y, 0)).flatMap { self.canvas(at: $0) }
        if hovered !== canvas { hovered?.pointerLeft() }
        hovered = canvas
        if let canvas { canvas.pointerMoved(to: canvas.convert(point, from: self)) }
    }

    override func mouseExited(with event: NSEvent) {
        hovered?.pointerLeft()
        hovered = nil
        NSCursor.arrow.set()
    }

    /// What selects the text of the conversation.
    weak var selector: (any TranscriptSelector)?

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { String(localized: "Conversation", bundle: #bundle) }

    /// Every row is offered to VoiceOver, those out of view too: a row without a canvas is an
    /// element made once and kept by the id of its row, which reads the text the row would draw and
    /// scrolls it into view when VoiceOver goes to it.
    override func accessibilityChildren() -> [Any]? {
        var kept: [String: RowElement] = [:]
        let children = ids.indices.map { index -> Any in
            if let canvas = canvas(at: index) { return canvas }
            let id = ids[index]
            let element = elements[id] ?? RowElement(document: self, id: id)
            kept[id] = element
            return element
        }
        elements = kept
        return children
    }

    /// The elements of the rows out of view, by the id of their row.
    private var elements: [String: RowElement] = [:]

    /// What VoiceOver reads of a row out of view.
    var accessibilityText: ((Int) -> String?)?

    /// Scrolls the row of id into view.
    func scrollIntoView(_ id: String) {
        guard let index = index(of: id) else { return }
        scrollTo(offset: offsets[index])
    }
}

/// RowElement is a row out of view as VoiceOver reads it: the text it would draw, where it stands.
@MainActor
final class RowElement: NSAccessibilityElement {
    private weak var document: TranscriptDocument?
    nonisolated let id: String

    init(document: TranscriptDocument, id: String) {
        self.document = document
        self.id = id
        super.init()
        setAccessibilityRole(.group)
        setAccessibilityParent(document)
    }

    // AppKit asks on the main thread: the element reads the document there.
    override nonisolated func accessibilityLabel() -> String? {
        nonisolated(unsafe) let element = self
        return MainActor.assumeIsolated { element.label }
    }

    override nonisolated func accessibilityFrame() -> NSRect {
        nonisolated(unsafe) let element = self
        return MainActor.assumeIsolated { element.frame }
    }

    /// The text of the selection within the row. Its range is not given: the value VoiceOver
    /// reads of a row is its label, not the texts the selection counts in.
    override nonisolated func accessibilitySelectedText() -> String? {
        nonisolated(unsafe) let element = self
        return MainActor.assumeIsolated { element.document?.selector?.selectedText(inRow: element.id) }
    }

    /// The action VoiceOver performs to bring an element into view.
    nonisolated static let scrollToVisible = NSAccessibility.Action(rawValue: "AXScrollToVisible")

    override nonisolated func accessibilityActionNames() -> [NSAccessibility.Action] {
        [Self.scrollToVisible]
    }

    override nonisolated func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        guard action == Self.scrollToVisible else { return }
        nonisolated(unsafe) let element = self
        MainActor.assumeIsolated { element.scrollIntoView() }
    }

    private var label: String? {
        guard let document, let index = document.index(of: id) else { return nil }
        return document.accessibilityText?(index)
    }

    private var frame: NSRect {
        guard let document, let index = document.index(of: id), let window = document.window else { return .zero }
        return window.convertToScreen(document.convert(document.frame(of: index), to: nil))
    }

    private func scrollIntoView() {
        document?.scrollIntoView(id)
    }
}
