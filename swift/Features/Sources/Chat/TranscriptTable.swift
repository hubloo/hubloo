import AppKit
import Composer
import DesignSystem
import Kit
import SwiftUI

/// TranscriptTable shows the conversation in AppKit: each row is laid out away from the main thread
/// and placed at a height known exactly, and only the rows near the view keep their layout and are
/// drawn, into layers, so a scroll moves layers on the render server and lays out nothing.
struct TranscriptTable: NSViewRepresentable {
    let model: ChatModel
    /// The height the composer floating over the bottom of the conversation takes.
    var bottomInset: CGFloat

    func makeCoordinator() -> TranscriptTableController {
        TranscriptTableController(model: model)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.configure(
            readingSize: context.environment.readingSize, zoom: context.environment.zoom,
            bubbleSpan: context.environment.bubbleSpan, bottomInset: bottomInset)
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: TranscriptTableController) {
        coordinator.stop()
    }

    /// The conversation takes the room it is offered: answering here spares SwiftUI asking Auto
    /// Layout, at each change of the chat, the size of a scroll view holding hundreds of rows.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// TranscriptTableController keeps the conversation in step with its model: it lays out the rows
/// that change, keeps the reader where they are, or at the bottom while they follow the text being
/// written, and lays out in the background the older rows as the session opens, the rows coming near
/// the view and those a new width left stale.
@MainActor
final class TranscriptTableController: NSObject {
    /// The rows laid out on the spot when a session opens: about two screens of a conversation.
    static let firstRows = 30
    /// The time an update lays out new rows on the main thread before it leaves the others to the
    /// background.
    static let mainBudget: Duration = .milliseconds(4)
    /// How long a block of code says it was copied.
    static let copiedDelay: Duration = .seconds(1.5)

    let model: ChatModel
    let scrollView: NSScrollView
    let document: TranscriptDocument

    /// The rows shown: the last rows of the conversation, all of them once the older ones are laid
    /// out.
    var rows = RowList()
    /// The rows above those shown, still laid out in the background.
    var hidden: [TranscriptRow] = []
    /// What each row shown was laid out from, and its height: every row has one, few keep their
    /// layout.
    var infos: [String: RowInfo] = [:]
    /// The rows laid out at another width, reading size, zoom or span of the bubbles than the
    /// conversation's, which the background lays out again.
    var staleIDs: Set<String> = []
    /// Whether rows went stale that staleIDs does not name yet: a new width makes every row stale,
    /// which the background names once it reaches them, rather than on each frame of a resize.
    var staleIDsOutdated = false
    /// The new widths, which stop the batches of rows away from the view laid out at a former one.
    let widthChanges = WidthChanges()
    /// The layouts kept: the rows near the view, and the last ones used.
    var cache = LayoutCache()
    var readingSize: ReadingSize = .medium
    /// The zoom every row is laid out at, the zoom of the app.
    var zoom = Zoom.actualSize
    /// How far across the conversation the messages of the user may run.
    var bubbleSpan = BubbleSpan.share
    /// The gap each row keeps under it, at the zoom of the rows: read for every row as they are
    /// placed, it is kept rather than computed again.
    var rowGap = Zoom.with(.actualSize) { Spacing.l }
    var width: CGFloat = 0
    var bottomInset: CGFloat = 0
    /// Whether the reader follows the bottom of the conversation.
    var isPinned = true
    /// The text the reader selected.
    var selection: TranscriptSelection?
    /// What a copy writes the text it takes to: the general pasteboard, or what a test reads.
    var copyText: (CopiedText) -> Void = { $0.write(to: .general) }
    /// What a click on a link does with its address.
    var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Where the reader's own last move left the top of the view: a move of the conversation
    /// itself shifts it along, so that the next move of theirs is measured from where they were.
    var readerTop: CGFloat = 0
    /// Where the top of the view stands, and where it stood before its last move.
    var viewTop: CGFloat = 0
    var topBeforeMove: CGFloat = 0
    /// The view easing to the bottom or back to an edge after a gesture.
    var ease: Ease?
    /// Whether a gesture of the reader moves the view, its momentum and its elastic edge included:
    /// nothing else moves it meanwhile.
    var isReaderScrolling = false
    /// Whether the reader moved the view since its bounds last changed.
    var readerMoved = false
    /// Whether the controller itself moves the view: only the moves of the reader unpin it.
    var isAdjusting = false
    var version = 0
    /// The loop laying out rows in the background, while it has some to lay out.
    var worker: Task<Void, Never>?
    var openedAgent: String?
    var isLoadingOlder = false
    /// How far the reader moved the view at its last move.
    var scrollStep: CGFloat = 0
    /// The revision of the rows of the model the conversation shows whole, nil while it shows part
    /// of them: the first rows the model kept since are not compared again.
    var shownRowsRevision: Int?
    /// The rows laid out on the main thread so far, which the tests count.
    var mainLayoutCount = 0
    /// The older pages brought since the reader last moved the view.
    var olderPagesUnasked = 0
    var rewind: RewindState?
    /// The rows the reader changed something in since the last update.
    var touched: Set<String> = []

    // What the reader opened, by the id of the row or of the message.
    var expandedFiles: [String: Bool] = [:]
    var fileAllLines: Set<String> = []
    var unfoldedCode: [String: Set<Int>] = [:]
    var copiedCode: [String: Set<Int>] = [:]
    var expandedPasted: Set<String> = []
    /// Whether each long block of tool lines shows every line, by the id of its row: as the reader
    /// chose, or unfolded on its own while a line it would fold away was open.
    var unfoldedTools: [String: Bool] = [:]

    var memos: [String: MarkdownMemoLayout] = [:]
    var lastRendered: [String: RenderedMarkdown] = [:]
    var hosted: [String: NSHostingController<AnyView>] = [:]
    var hostedHeights: [String: HostedHeight] = [:]
    /// What each view a card hosts was made from, by the key of its slot.
    var hostedCards: [String: HostedCard] = [:]

    /// RowInfo is what a row was laid out from: its content and state, the width, the reading size,
    /// the zoom and the span of the bubbles, and the height the layout took.
    struct RowInfo: Sendable {
        let row: TranscriptRow
        let state: RowState
        let width: CGFloat
        let readingSize: ReadingSize
        let zoom: Zoom
        let bubbleSpan: BubbleSpan
        let height: CGFloat
        let version: Int
    }

    /// HostedCard is what the view a card hosts was made from: the card, what the reader did with
    /// it, its context, and the reading size and the zoom it draws at.
    struct HostedCard: Equatable {
        let entry: CardEntry
        let state: CardRowState
        let context: CardContext
        let readingSize: ReadingSize
        let zoom: Zoom
    }

    /// HostedHeight is the height a view of its own took, with what it was measured for.
    struct HostedHeight: Equatable {
        let content: Int
        let width: CGFloat
        let readingSize: ReadingSize
        let zoom: Zoom
        let bubbleSpan: BubbleSpan
        let height: CGFloat
    }

    init(model: ChatModel) {
        self.model = model
        document = TranscriptDocument(frame: .zero)
        scrollView = NSScrollView()
        super.init()
        document.controller = self
        document.configure = { [weak self] canvas, index in self?.configure(canvas, row: index) }
        document.selector = self
        document.onEscape = { [weak model] in model?.escapeInConversation() ?? false }
        document.onPress = { [weak self] point in self?.pressed(at: point) }
        document.onCardKey = { [weak self] key in
            guard let self else { return false }
            return model.send(key: key, to: keyedCard())
        }
        document.holdsCardKeys = { [weak self] in self?.keyedCard() != nil }
        document.onResign = { [weak model] in model?.giveKeys(to: nil) }
        model.showQuickLook = { [weak self] files, selected in self?.document.preview(files, selected: selected) }
        document.onReaderScroll = { [weak self] step in self?.readerDidScroll(by: step) }
        document.pointer.isListOpen = { [weak model] in model?.composer.suggestions.isEmpty == false }
        document.accessibilityText = { [weak self] index in self?.accessibilityText(of: index) }
        model.didToggleDetail = { [weak self] entryID in self?.detailToggled(entryID) }
        model.renderCache.didRender = { [weak self] id in self?.rendered(id) }
        let clip = TranscriptClipView()
        clip.isReaderScrolling = { [weak self] in self?.isReaderScrolling ?? false }
        scrollView.contentView = clip
        scrollView.documentView = document
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.verticalScrollElasticity = .allowed
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.wantsLayer = true
        scrollView.contentView.wantsLayer = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.postsFrameChangedNotifications = true
        document.autoresizingMask = [.width]
        observeScrolling()
        updateInsets()
        observe()
        observeComposerList()
    }

    /// Stops the work in the background, the conversation leaving the window.
    func stop() {
        worker?.cancel()
        worker = nil
        cancelEase()
        document.endPreview()
        isStopped = true
    }

    /// Whether the conversation left the window: nothing is laid out anymore.
    var isStopped = false

    // MARK: - Updates

    /// Brings the conversation in step with the model.
    func apply() {
        guard width > 0, !isStopped else { return }
        let snapshot = snapshot()
        if snapshot.openedAgent != openedAgent {
            openedAgent = snapshot.openedAgent
            reset()
        }
        // A conversation that held no item yet opens on the first that come, as when it opened.
        if hidden.isEmpty, !rows.contains(where: \.isItem), snapshot.rows.contains(where: \.isItem) {
            rows = RowList()
        }
        if rows.isEmpty, hidden.isEmpty {
            open(snapshot)
            return
        }
        let all = snapshot.rows
        // The rows above those shown stay hidden while the background lays them out. The first row
        // shown may be gone, a group of tools taking the older items of its page under another id:
        // the first row still there stands for it.
        let firstShown = firstSurvivor(in: all)
        // All the rows shown are the model's own array, which a comparison takes by its storage.
        let shown = firstShown.map { $0 == 0 ? all : RowList(all[$0...]) } ?? all
        if firstShown == nil {
            hidden = []
        } else if let firstShown,
            hidden.count != firstShown || (firstShown > 0 && hidden.last?.id != all[firstShown - 1].id)
        {
            // Older rows came above the hidden ones: they are laid out with them.
            hidden = Array(all[..<firstShown])
            wake()
        }
        let showsAll = hidden.isEmpty && firstShown == 0
        let knownSame =
            showsAll ? shownRowsRevision.flatMap { model.rowsBuilder.keptRows(since: $0) } ?? 0 : 0
        update(to: shown, snapshot: snapshot, keepAnchor: false, knownSame: knownSame)
        shownRowsRevision = showsAll ? snapshot.rowsRevision : nil
        if snapshot.rewind != rewind {
            rewind = snapshot.rewind
            updateOpacity()
        }
        loadOlderIfNear()
    }

    /// Opens a conversation: its last rows laid out on the spot, the bottom in view, the rows above
    /// laid out in the background.
    func open(_ snapshot: Snapshot) {
        let all = snapshot.rows
        let split = max(all.count - Self.firstRows, 0)
        hidden = Array(all[..<split])
        rows = RowList(all[split...])
        for row in rows { layOutOnMain(row, state: state(for: row, snapshot: snapshot)) }
        rewind = snapshot.rewind
        isPinned = true
        document.batch {
            placeRows()
            scrollToBottom()
        }
        wake()
        // A conversation shorter than the view has no row hidden above to wait for: the page
        // before it comes at once.
        loadOlderIfNear()
    }

    func reset() {
        worker?.cancel()
        worker = nil
        shownRowsRevision = nil
        rows = RowList()
        hidden = []
        infos = [:]
        staleIDs = []
        staleIDsOutdated = false
        olderPagesUnasked = 0
        cache = LayoutCache()
        memos = [:]
        isPinned = true
        selection = nil
        placeRows()
    }

    /// Moves the conversation to the given rows, laying out those whose content or state changed,
    /// keeping the reader where they are: on the row at the top of the view, or at the bottom while
    /// they follow it. A row laid out at another width, reading size or zoom is left to the
    /// background.
    func update(to shown: RowList, snapshot: Snapshot, keepAnchor: Bool, knownSame: Int = 0) {
        let wasPinned = followsBottom && !keepAnchor
        let anchor = wasPinned ? nil : captureAnchor()
        let old = rows
        let change = RowsChange(from: old, to: shown, knownSame: knownSame)
        rows = shown
        // Rows equal to those shown compare their strings by their storage: an update that brings
        // no new item checks only the rows that follow the live text and those the reader touched.
        // The rows that come are laid out with those that changed: the background only lays out
        // again a row that has a layout, or a height to come.
        var candidates = Set(changeable(shown, snapshot: snapshot))
        switch change {
        case .same: break
        case .changed(let indices): candidates.formUnion(indices)
        case .inserted(let range, let indices), .spliced(_, let range, let indices):
            candidates.formUnion(range)
            candidates.formUnion(indices)
        case .replaced: candidates.formUnion(shown.indices.filter { infos[shown[$0].id]?.row != shown[$0] })
        }
        touched = []
        let heights = layOut(candidates, of: shown, snapshot: snapshot)
        document.batch {
            place(change, from: old, to: shown, heights: heights)
            if case .same = change {} else { keepSelectionValid() }
            for index in candidates { document.reconfigure(index) }
            if wasPinned {
                scrollToBottom()
            } else if let anchor {
                restore(anchor, leaving: old)
            }
        }
    }

    /// Lays out the rows of candidates whose content or state changed, the last first; past the
    /// budget of a frame, a row never laid out takes a height to come and is left to the
    /// background, the reader kept on their row when it lands. Returns the heights that changed,
    /// those of the rows laid out for the first time included.
    func layOut(_ candidates: Set<Int>, of shown: RowList, snapshot: Snapshot) -> [(Int, CGFloat)] {
        var heights: [(Int, CGFloat)] = []
        let start = ContinuousClock.now
        for index in candidates.sorted().reversed() {
            let row = shown[index]
            let state = state(for: row, snapshot: snapshot)
            if let info = infos[row.id], info.state == state, info.row == row { continue }
            let before = infos[row.id]?.height
            if before == nil, ContinuousClock.now - start > Self.mainBudget {
                estimate(row, state: state)
                continue
            }
            let info = layOutOnMain(row, state: state)
            if before != info.height { heights.append((index, info.height + rowGap)) }
        }
        return heights
    }

    /// Gives the document every row and its height.
    func placeRows() {
        document.setRows(rows.map(\.id), heights: rows.map { height(of: $0) })
    }

    func height(of row: TranscriptRow) -> CGFloat {
        guard let info = infos[row.id] else { return rowGap }
        return info.height + rowGap
    }
}
