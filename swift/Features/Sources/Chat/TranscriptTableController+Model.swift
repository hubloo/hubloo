import AppKit
import Composer
import DesignSystem
import Kit
import SwiftUI

extension TranscriptTableController {
    // MARK: - Configuration

    /// Takes what SwiftUI gives the conversation: the reading size, the zoom, how far the bubbles of
    /// the user run and the room of the composer.
    func configure(
        readingSize: ReadingSize, zoom: Zoom, bubbleSpan: BubbleSpan = .share, bottomInset: CGFloat
    ) {
        if zoom != self.zoom { zoomChanged(to: zoom) }
        if bottomInset != self.bottomInset {
            self.bottomInset = bottomInset
            updateInsets()
            if followsBottom { scrollToBottom() }
            // The edge of the composer moved, under a pointer that may not have.
            document.rowsMovedUnderPointer()
        }
        if readingSize != self.readingSize {
            self.readingSize = readingSize
            memos = [:]
            giveCardsTheReadingSize()
            relayoutForNewSize()
        }
        if bubbleSpan != self.bubbleSpan {
            self.bubbleSpan = bubbleSpan
            relayoutForNewSize()
            // The messages waiting, views of their own, are measured again.
            apply()
        }
    }

    /// Hands every card its context at the reading size of the conversation, which its element lays
    /// it out at: a row laid out again at a new size keeps the state it was given.
    private func giveCardsTheReadingSize() {
        for (id, info) in infos {
            guard case .card(let entry) = info.row else { continue }
            var state = info.state
            state.cardContext = model.cardContext(for: entry, readingSize: readingSize)
            infos[id] = RowInfo(
                row: info.row, state: state, width: info.width, readingSize: info.readingSize, zoom: info.zoom,
                bubbleSpan: info.bubbleSpan, height: info.height, version: info.version)
        }
    }

    /// Lays the conversation out again at a new zoom, the reader kept where they read: the
    /// insets, the readable width and every row follow it.
    func zoomChanged(to zoom: Zoom) {
        let anchor = followsBottom ? nil : captureAnchor()
        self.zoom = zoom
        rowGap = Zoom.with(zoom) { Spacing.l }
        memos = [:]
        updateInsets()
        if !isStopped, width > 0 { width = contentWidth(for: scrollView.contentSize.width) }
        // The batches of rows away from the view, laid out at the zoom before, stop.
        widthChanges.advance()
        relayoutForNewSize(keeping: anchor, scalingAnchor: true)
    }

    func updateInsets() {
        // Each row keeps the gap under it, the last one too, which stands in for the bottom margin.
        let top = Zoom.with(zoom) { Spacing.xl }
        scrollView.contentInsets = NSEdgeInsets(top: top, left: 0, bottom: bottomInset, right: 0)
    }

    /// The width the rows are laid out at: the whole width of the conversation, less its sides.
    static func contentWidth(for width: CGFloat) -> CGFloat {
        max(width - Spacing.chatSide * 2, 1)
    }

    /// The width the rows are laid out at in a view of the given width, at the zoom of the rows.
    func contentWidth(for width: CGFloat) -> CGFloat {
        Zoom.with(zoom) { Self.contentWidth(for: width) }
    }

    @objc func frameDidChange() {
        let width = contentWidth(for: scrollView.contentSize.width)
        guard width != self.width else {
            // A view grown taller as the window takes a new zoom shows rows still at the zoom before:
            // they lay out on the spot. Rows at a width before wait for the background.
            if hasRowInViewAtAnotherScale { relayoutForNewSize() } else if followsBottom { scrollToBottom() }
            return
        }
        let isFirst = self.width == 0
        self.width = width
        if isFirst { apply() } else { relayoutForNewWidth() }
    }

    // MARK: - Observation

    /// Runs apply whenever what the conversation shows changes in the model, once per turn of the
    /// run loop however many changes it holds.
    func observe() {
        withObservationTracking {
            _ = snapshot()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isStopped else { return }
                self.apply()
                self.observe()
            }
        }
    }

    /// Follows the "/" and "@" list of the composer, which opens over the rows and takes none of
    /// the room of the composer: as it opens, closes or changes, a pointer standing still says what
    /// lies under it once the list rests, as it does when the composer grows.
    func observeComposerList() {
        withObservationTracking {
            _ = model.composer.suggestions
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isStopped else { return }
                self.document.rowsMovedUnderPointer()
                self.observeComposerList()
            }
        }
    }

    /// Snapshot is what the conversation reads of the model.
    struct Snapshot {
        var rows: RowList
        var live: [String: String]
        var streaming: [StreamingText]
        var isBusy: Bool
        var openTools: Set<String>
        var rewind: RewindState?
        var openedAgent: String?
        /// The revision of the rows, which changes with them.
        var rowsRevision: Int
        /// The index among the rows of the one that follows the live text.
        var liveRow: Int?
    }

    func snapshot() -> Snapshot {
        let rows = model.rows
        let liveRow = model.rowsBuilder.liveRow
        var live: [String: String] = [:]
        // The one row following the live text, which the rows builder points at.
        if let liveRow, rows.indices.contains(liveRow) {
            switch rows[liveRow] {
            case .agentText(let id, _, true), .plan(let id, _, true): live[id] = model.liveText(of: id)
            default: break
            }
        }
        // The details open are toggled through the conversation itself, which lays out the row:
        // they are read, not observed.
        let openTools = model.openDetails
        // The rows always end on the streaming row, which shows the text of items not received yet.
        let streaming = model.streamingTexts.map { StreamingText(id: $0.id, text: $0.text) }
        return Snapshot(
            rows: rows, live: live, streaming: streaming, isBusy: model.isBusy, openTools: openTools,
            rewind: model.rewind, openedAgent: model.openedAgent?.id, rowsRevision: model.rowsBuilder.revision,
            liveRow: liveRow)
    }
}
