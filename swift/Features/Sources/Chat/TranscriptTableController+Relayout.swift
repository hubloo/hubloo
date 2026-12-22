import AppKit
import DesignSystem

extension TranscriptTableController {
    /// Lays every row out again for a new reading size, zoom or span of the bubbles: those in view on the spot, the
    /// others in the background, the reader kept on the row they read, or on the anchor taken before
    /// the change. A new zoom keeps them at the same share of that row, as its text scales; the rows
    /// a zoom out brings into view are laid out on the spot too.
    func relayoutForNewSize(keeping kept: Anchor? = nil, scalingAnchor: Bool = false) {
        guard width > 0, !rows.isEmpty, !isStopped else { return }
        staleIDsOutdated = true
        let anchor = kept ?? (followsBottom ? nil : captureAnchor())
        let anchorHeight = anchor.flatMap { infos[$0.id]?.height }
        var laidOut: Set<Int> = []
        var pass = 0
        repeat {
            let visible = document.indices(in: scrollView.contentView.bounds).filter {
                rows.indices.contains($0) && !laidOut.contains($0)
            }
            let changes = layOutInView(visible.filter { infos[rows[$0].id].map(isStale) == true })
            laidOut.formUnion(visible)
            document.batch {
                document.setHeights(changes)
                for index in visible { document.reconfigure(index) }
                if followsBottom {
                    scrollToBottom()
                } else if let anchor {
                    restore(scalingAnchor ? scaled(anchor, from: anchorHeight) : anchor)
                }
            }
            pass += 1
        } while scalingAnchor && pass < Self.relayoutPasses && hasRowInViewAtAnotherScale
        wake()
    }

    /// Lays every row out again for a new width, all of them in the background, those in view
    /// first: a resize changes the width frame after frame, as the window or a column moves, and
    /// laying out and drawing the rows in view on each would miss the frames of a wide window. Until
    /// its new layout comes, a row shows the one it has, centred in its new width.
    func relayoutForNewWidth() {
        guard width > 0, !rows.isEmpty else { return }
        staleIDsOutdated = true
        widthChanges.advance()
        // The views of their own of the rows in view follow the centre of their row.
        for index in document.indices(in: scrollView.contentView.bounds) { document.reconfigure(index) }
        if followsBottom { scrollToBottom() }
        wake()
    }

    /// Names the stale rows, once a new width, reading size or zoom left them unnamed.
    func nameStaleRows() {
        guard staleIDsOutdated else { return }
        staleIDsOutdated = false
        staleIDs = Set(infos.compactMap { isStale($0.value) ? $0.key : nil })
    }

    /// The most passes a zoom lays out the rows in view in: a zoom out brings into view rows that
    /// the pass before had not laid out, fewer at each pass, and each pass lays out those alone.
    static let relayoutPasses = 10

    /// Lays the rows of indices out again in their state, the main thread waiting for them: on
    /// every core those whose texts the render cache holds whole, as it holds a complete message;
    /// on the main thread, from the cache, those it does not, a text being written or one still
    /// rendering. Returns their new heights.
    func layOutInView(_ indices: [Int]) -> [(Int, CGFloat)] {
        let jobs = indices.compactMap { index in infos[rows[index].id].map { (index: index, info: $0) } }
        guard !jobs.isEmpty else { return [] }
        let messages = model.renderCache.renderedMessages
        let results = LayoutResults(count: jobs.count)
        let shown = jobs.map { Job(row: $0.info.row, state: $0.info.state) }
        let (width, readingSize, zoom, bubbleSpan) = (width, readingSize, zoom, bubbleSpan)
        let threads = max(1, min(shown.count, ProcessInfo.processInfo.activeProcessorCount))
        DispatchQueue.concurrentPerform(iterations: threads) { thread in
            for offset in stride(from: thread, to: shown.count, by: threads) {
                let context = RowContext(
                    width: width, readingSize: readingSize, zoom: zoom, bubbleSpan: bubbleSpan
                ) { text, id, isStreaming in
                    if !isStreaming, let rendered = messages.markdown(text, id: id) { return rendered }
                    results.miss(at: offset)
                    return nil
                }
                results.set(NativeRows.layout(shown[offset].row, state: shown[offset].state, in: context), at: offset)
            }
        }
        let layouts = results.layouts
        let missed = results.missed
        return jobs.enumerated().map { offset, job in
            let info =
                missed.contains(offset)
                ? layOutOnMain(job.info.row, state: job.info.state)
                : keep(layouts[offset], of: job.info.row, state: job.info.state)
            return (job.index, info.height + rowGap)
        }
    }

    /// Whether a row in view is still laid out at another reading size, zoom or span of the bubbles.
    /// One laid out at another width alone is not: as a resize goes on, the rows in view wait for the background.
    var hasRowInViewAtAnotherScale: Bool {
        document.indices(in: scrollView.contentView.bounds).contains { index in
            rows.indices.contains(index) && infos[rows[index].id].map(isAtAnotherScale) == true
        }
    }

    /// The anchor at the same share of its row, whose height was oldHeight before it laid out
    /// again.
    private func scaled(_ anchor: Anchor, from oldHeight: CGFloat?) -> Anchor {
        guard let oldHeight, oldHeight > 0, let height = infos[anchor.id]?.height, anchor.offset > 0 else {
            return anchor
        }
        return Anchor(id: anchor.id, offset: anchor.offset * height / oldHeight)
    }

    /// Whether a row was laid out at another width, reading size, zoom or span of the bubbles than the
    /// conversation's.
    func isStale(_ info: RowInfo) -> Bool {
        info.width != width || isAtAnotherScale(info)
    }

    /// Whether a row was laid out at another reading size, zoom or span of the bubbles than the
    /// conversation's.
    func isAtAnotherScale(_ info: RowInfo) -> Bool {
        info.readingSize != readingSize || info.zoom != zoom || info.bubbleSpan != bubbleSpan
    }
}
