import AppKit
import Composer
import DesignSystem
import Kit
import SwiftUI

extension TranscriptTableController {
    /// Lays a row out on the main thread: one that changed, such as the text being written, whose
    /// Markdown the render cache renders from where it left it, and whose blocks that did not change
    /// keep their layout. A long text the cache renders away from the main thread shows its plain
    /// text until it lands.
    @discardableResult
    func layOutOnMain(_ row: TranscriptRow, state: RowState) -> RowInfo {
        let cache = model.renderCache
        let context = RowContext(
            width: width, readingSize: readingSize, zoom: zoom, bubbleSpan: bubbleSpan,
            markdown: { [weak self] text, id, isStreaming in
                // A layout on the main thread reads the cache of the main thread.
                MainActor.assumeIsolated {
                    let rendered = cache.markdown(text, id: id, isStreaming: isStreaming)
                    if isStreaming {
                        if let rendered { self?.lastRendered[id] = rendered }
                        return rendered ?? self?.lastRendered[id]
                    }
                    return rendered
                }
            }, memo: memo(for: row.id))
        let layout = NativeRows.layout(row, state: state, in: context)
        mainLayoutCount += 1
        return keep(layout, of: row, state: state)
    }

    /// Keeps what a row was laid out from, at the reading size, zoom and span of the bubbles of the
    /// conversation and at its width, or at the width given, and its layout in the cache unless far from the view.
    @discardableResult
    func keep(
        _ layout: RowLayout, of row: TranscriptRow, state: RowState, width laidWidth: CGFloat? = nil,
        caching: Bool = true
    ) -> RowInfo {
        version += 1
        let info = RowInfo(
            row: row, state: state, width: laidWidth ?? width, readingSize: readingSize, zoom: zoom,
            bubbleSpan: bubbleSpan, height: layout.height, version: version)
        infos[row.id] = info
        // A row laid out at a width the conversation left since stays stale.
        if !isStale(info) { staleIDs.remove(row.id) }
        if caching { cache.insert(layout, for: row.id, version: version) } else { cache.remove(row.id) }
        return info
    }

    /// Gives a row a height to come, from the lines it is estimated at, for the background to lay it
    /// out.
    func estimate(_ row: TranscriptRow, state: RowState) {
        version += 1
        let lines = CGFloat(estimatedLines(of: row))
        let height = lines * Self.estimatedLineHeight * zoom.factor
        infos[row.id] = RowInfo(
            row: row, state: state, width: width, readingSize: readingSize, zoom: zoom, bubbleSpan: bubbleSpan,
            height: height, version: version)
        staleIDs.insert(row.id)
        wake()
    }

    /// The characters of a line, and its height at the actual size, a row to come is given.
    static let estimatedCharactersPerLine = 90
    static let estimatedLineHeight: CGFloat = 20
    /// The lines a file to come is given: its header and the first lines of its diff, folded.
    static let estimatedFileLines = 4

    /// The lines a row to come is given. The work of the agent counts its lines, a line of tools or
    /// a sub-agent each, without reading the input of a call: shown again in a long conversation, it
    /// brings thousands of rows to estimate in one update. The other rows count the characters
    /// VoiceOver reads of them.
    func estimatedLines(of row: TranscriptRow) -> Int {
        switch row {
        case .tools(let id, let entries):
            let unfolded = unfoldedTools[id] ?? false
            let folds = entries.count >= ToolPresentation.fewestLinesToFold
            return ToolPresentation.shown(entries, unfolded: unfolded).count + (folds ? 1 : 0)
        case .file: return Self.estimatedFileLines
        case .agents(_, let entries): return max(1, entries.count)
        default: return max(1, (accessibilityText(of: row) ?? "").count / Self.estimatedCharactersPerLine)
        }
    }

    /// The layout of a row at its version, when it is kept.
    func layout(of id: String) -> RowLayout? {
        guard let info = infos[id] else { return nil }
        return cache.layout(for: id, version: info.version)
    }

    func memo(for id: String) -> MarkdownMemoLayout {
        if let memo = memos[id] { return memo }
        let memo = MarkdownMemoLayout()
        memos[id] = memo
        return memo
    }

    // One case per kind of row: the switch grows with them, and stays exhaustive.
    // swiftlint:disable cyclomatic_complexity

    /// The state of a row: what the reader opened in it, and the live text it follows.
    func state(for row: TranscriptRow, snapshot: Snapshot) -> RowState {
        var state = RowState()
        switch row {
        case .user(let user):
            state.pastedExpanded = expandedPasted.contains(user.id)
        case .agentText(let id, _, let followsLive), .plan(let id, _, let followsLive):
            state = textState(id: id, followsLive: followsLive, snapshot: snapshot)
        case .tools(let id, let entries):
            state = toolsState(id: id, entries: entries, snapshot: snapshot)
        case .file(let id, _):
            state.fileExpanded = expandedFiles[id]
            state.fileAllLines = fileAllLines.contains(id)
        case .queued(let message):
            state.hostedHeight = queuedHeight(message)
        case .streaming:
            state = textState(id: snapshot.streaming.last?.id ?? "", followsLive: false, snapshot: snapshot)
            state.streaming = snapshot.streaming
            state.isStreaming = true
        case .compaction(let id, _, _):
            state.openTools = Self.opened([id], in: snapshot)
        case .agents(_, let entries):
            state.openTools = Self.opened(entries.map(\.id), in: snapshot)
        case .card(let entry):
            state.card = model.cardState(entry.id)
            state.card.isSending = model.cardsSending.contains(entry.card.cardID)
            state.cardContext = model.cardContext(for: entry, readingSize: readingSize)
        case .received(let message):
            state.senderSessionID = model.holdsSender(of: message) ? message.sender.sessionID : nil
        case .notice, .agentPrompt, .peerMessage, .opening:
            break
        }
        addCodeStates(of: row, to: &state)
        return state
    }
    // swiftlint:enable cyclomatic_complexity

    /// The state of a block of tool lines: whether it shows every line, and the details open among
    /// the lines it shows. Unfolded on its own, a block stays so until the reader folds it, even
    /// once its open line closes; a detail folded away with its line is neither measured nor laid
    /// out.
    private func toolsState(id: String, entries: [ToolEntry], snapshot: Snapshot) -> RowState {
        var state = RowState()
        if unfoldedTools[id] == nil, ToolPresentation.unfoldsByDefault(entries, open: snapshot.openTools) {
            unfoldedTools[id] = true
        }
        state.toolsUnfolded = unfoldedTools[id] ?? false
        for entry in ToolPresentation.shown(entries, unfolded: state.toolsUnfolded)
        where snapshot.openTools.contains(entry.id) {
            state.openTools[entry.id] = detailHeight(entry)
        }
        return state
    }

    /// The blocks of code unfolded and copied of each text of a row that holds several.
    private func addCodeStates(of row: TranscriptRow, to state: inout RowState) {
        for key in PeerMessageText.textKeys(of: row) {
            state.unfoldedByKey[key] = unfoldedCode[key]
            state.copiedByKey[key] = copiedCode[key]
        }
    }

    /// The contents among ids the reader opened, which hold no view of their own.
    static func opened(_ ids: [String], in snapshot: Snapshot) -> [String: CGFloat] {
        Dictionary(ids.filter(snapshot.openTools.contains).map { ($0, 0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The state of a text of the agent: its blocks of code opened or copied, and the live text it
    /// follows when it is the last.
    func textState(id: String, followsLive: Bool, snapshot: Snapshot) -> RowState {
        var state = RowState()
        if followsLive {
            state.live = snapshot.live[id] ?? ""
            state.isStreaming = snapshot.isBusy
        }
        state.unfoldedCode = unfoldedCode[id] ?? []
        state.copiedCode = copiedCode[id] ?? []
        return state
    }

    /// A long text rendered away from the main thread landed: its row lays out again.
    func rendered(_ id: String) {
        guard
            let index = rows.firstIndex(where: { row in
                switch row {
                case .agentText(let rowID, _, _), .plan(let rowID, _, _), .compaction(let rowID, _, _): rowID == id
                case .streaming: true
                default: PeerMessageText.textKeys(of: row).contains(id)
                }
            }), let info = infos[rows[index].id]
        else { return }
        let anchor = followsBottom ? nil : captureAnchor()
        let laid = layOutOnMain(info.row, state: info.state)
        document.batch {
            document.setHeight(laid.height + rowGap, at: index)
            document.reconfigure(index)
            if followsBottom { scrollToBottom() } else if let anchor { restore(anchor) }
        }
    }

    // MARK: - The background

    /// Starts the loop laying out rows in the background, if it is not running: it runs while rows
    /// are hidden, stale or near the view without a layout, and stops with the conversation.
    func wake() {
        guard worker == nil, !isStopped else { return }
        let widthChanges = widthChanges
        worker = Task.detached(priority: .userInitiated) { [weak self] in
            while !Task.isCancelled {
                guard let batch = await self?.nextBatch() else { break }
                let laid = TranscriptTableController.layOut(batch, widthChanges: widthChanges)
                guard !Task.isCancelled, let self else { break }
                if let laid { await self.deliver(laid, of: batch) }
            }
            await self?.workerEnded()
        }
    }

    private func workerEnded() {
        worker = nil
    }

    /// BatchKind is why rows are laid out in the background.
    enum BatchKind: Sendable {
        /// Rows near the view, without a layout or stale.
        case near
        /// The last of the hidden rows.
        case hidden
        /// Rows laid out at another width, reading size, zoom or span of the bubbles, or given a height
        /// to come, away from the view.
        case stale
    }

    /// Batch is rows to lay out in the background, at a width, a reading size, a zoom and a span of the
    /// bubbles, with the count of new widths it was made at.
    struct Batch: Sendable {
        let kind: BatchKind
        let jobs: [Job]
        let width: CGFloat
        let readingSize: ReadingSize
        let zoom: Zoom
        let bubbleSpan: BubbleSpan
        let widthChange: Int
    }

    /// Job is a row to lay out, in its state.
    struct Job: Sendable {
        let row: TranscriptRow
        let state: RowState
    }

    /// How far from the view the background keeps the layouts of the rows, as a share of its
    /// height on each side.
    static let nearScreens: CGFloat = 3
    /// The most rows of a batch near the view: what comes into view first is shown first.
    static let nearBatch = 24
    /// The most rows of a batch of hidden or stale rows.
    static let farBatch = 400

    /// The rows the background lays out next: near the view first, then the hidden ones, then the
    /// stale ones; nil when none is left.
    func nextBatch() -> Batch? {
        guard !isStopped else { return nil }
        let near = nearRows()
        if !near.isEmpty {
            return batch(.near, near.prefix(Self.nearBatch).map { rows[$0] })
        }
        if !hidden.isEmpty {
            // The first pages come small, so the rows just above show soon.
            let size = min(Self.farBatch, max(Self.firstRows, rows.count / 2))
            return batch(.hidden, Array(hidden.suffix(size)))
        }
        nameStaleRows()
        let stale = staleIDs.prefix(Self.farBatch).compactMap { infos[$0]?.row }
        if !stale.isEmpty { return batch(.stale, stale) }
        staleIDs = []
        return nil
    }

    private func batch(_ kind: BatchKind, _ rows: [TranscriptRow]) -> Batch {
        let snapshot = snapshot()
        let jobs = rows.map { row in
            Job(row: row, state: infos[row.id]?.state ?? state(for: row, snapshot: snapshot))
        }
        return Batch(
            kind: kind, jobs: jobs, width: width, readingSize: readingSize, zoom: zoom, bubbleSpan: bubbleSpan,
            widthChange: widthChanges.current)
    }

    /// The rows near the view whose layout is missing or stale, the nearest first. A fast scroll
    /// reaches further ahead, as far as its last step goes in a few frames, and those ahead come
    /// first.
    func nearRows() -> [Int] {
        let bounds = scrollView.contentView.bounds
        var region = bounds.insetBy(dx: 0, dy: -bounds.height * Self.nearScreens)
        let ahead = scrollStep * Self.framesAhead
        if ahead < 0 {
            region = CGRect(x: region.minX, y: region.minY + ahead, width: region.width, height: region.height - ahead)
        } else {
            region.size.height += ahead
        }
        let center = bounds.midY + scrollStep * Self.framesAhead / 4
        return document.indices(in: region).filter { index in
            guard rows.indices.contains(index), let info = infos[rows[index].id] else { return false }
            return isStale(info) || layout(of: rows[index].id) == nil
        }.sorted { abs(document.offsets[$0] - center) < abs(document.offsets[$1] - center) }
    }

    /// How many frames of the last step of a scroll the background lays out ahead of the view.
    static let framesAhead: CGFloat = 12

    /// Lays out a batch on a few threads: the rows near the view on half the cores, so they show
    /// soon; the others on two, so laying out a long session in the background leaves the machine
    /// to the reader. A batch of rows away from the view stops at a new width, which leaves its
    /// layouts nothing to stand for: nil.
    nonisolated static func layOut(_ batch: Batch, widthChanges: WidthChanges) -> [RowLayout]? {
        let results = LayoutResults(count: batch.jobs.count)
        let context = RowContext.background(
            width: batch.width, readingSize: batch.readingSize, zoom: batch.zoom, bubbleSpan: batch.bubbleSpan)
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let threads = max(1, min(batch.jobs.count, batch.kind == .near ? cores / 2 : 2))
        let isInterrupted: @Sendable () -> Bool = { batch.kind != .near && widthChanges.current != batch.widthChange }
        DispatchQueue.concurrentPerform(iterations: threads) { thread in
            for index in stride(from: thread, to: batch.jobs.count, by: threads) {
                if isInterrupted() { return }
                let job = batch.jobs[index]
                results.set(NativeRows.layout(job.row, state: job.state, in: context), at: index)
            }
        }
        return isInterrupted() ? nil : results.layouts
    }

    /// Takes the layouts of a batch: rows still as they were laid out keep them, those near the
    /// view in the cache; the hidden rows come above, the reader kept on their row. Rows near the
    /// view take a layout at a width the conversation left since, rather than none, as a resize
    /// goes on: they stay stale, and the background lays them out again. A batch laid out at a
    /// reading size, a zoom or a span of the bubbles the conversation left is let go whole.
    func deliver(_ layouts: [RowLayout], of batch: Batch) {
        guard !isStopped, batch.readingSize == readingSize, batch.zoom == zoom, batch.bubbleSpan == bubbleSpan,
            batch.width == width || batch.kind == .near
        else { return }
        let anchor = followsBottom ? nil : captureAnchor()
        if case .hidden = batch.kind {
            let ids = batch.jobs.map(\.row.id)
            guard hidden.suffix(ids.count).map(\.id) == ids else { return }
            // The last rows of the page stand right above those shown, where a reader scrolling up
            // comes first: they keep their layout.
            let nearTop = batch.jobs.count - Self.nearBatch
            for (index, (job, layout)) in zip(batch.jobs, layouts).enumerated() {
                keep(layout, of: job.row, state: job.state, caching: index >= nearTop)
            }
            hidden.removeLast(ids.count)
            rows.prepend(contentsOf: batch.jobs.map(\.row))
        }
        document.batch {
            if case .hidden = batch.kind {
                placeRows()
                loadOlderIfNear()
            } else {
                deliverShown(layouts, of: batch)
            }
            if followsBottom { scrollToBottom() } else if let anchor { restore(anchor) }
        }
    }

    /// Takes the layouts of rows shown, still as they were laid out. The rows take their height
    /// before their layout, so each canvas draws its layout at the height it has, not at the one
    /// estimated for its row.
    private func deliverShown(_ layouts: [RowLayout], of batch: Batch) {
        var changes: [(Int, CGFloat)] = []
        var laidOut: [Int] = []
        for (job, layout) in zip(batch.jobs, layouts) {
            guard let info = infos[job.row.id], info.row == job.row, info.state == job.state,
                let index = document.index(of: job.row.id)
            else { continue }
            // A row the main thread laid out at the width of the conversation keeps that layout.
            if batch.width != width, !isStale(info) { continue }
            keep(
                layout, of: job.row, state: job.state, width: batch.width,
                caching: batch.kind == .near || document.canvas(at: index) != nil)
            // A row laid out at another zoom takes the gap under it at the new one, even at the same
            // height.
            if info.height != layout.height || info.zoom != zoom { changes.append((index, layout.height + rowGap)) }
            laidOut.append(index)
        }
        document.setHeights(changes)
        for index in laidOut { document.reconfigure(index) }
    }
}
