import AppKit
import Composer
import DesignSystem
import Kit
import SwiftUI

extension TranscriptTableController {
    // MARK: - Configuration

    /// Takes what SwiftUI gives the conversation: the reading size and the room of the composer.
    func configure(readingSize: ReadingSize, bottomInset: CGFloat) {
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
            relayoutForNewSize()
        }
    }

    func updateInsets() {
        // Each row keeps the gap under it, the last one too, which stands in for the bottom margin.
        scrollView.contentInsets = NSEdgeInsets(top: Spacing.xl, left: 0, bottom: bottomInset, right: 0)
    }

    /// The width the rows are laid out at: the readable width of the conversation, less its sides.
    static func contentWidth(for width: CGFloat) -> CGFloat {
        max(min(Size.readableChat, width - Spacing.xl * 2), 1)
    }

    @objc func frameDidChange() {
        let width = Self.contentWidth(for: scrollView.contentSize.width)
        guard width != self.width else {
            if followsBottom { scrollToBottom() }
            return
        }
        let isFirst = self.width == 0
        self.width = width
        if isFirst { apply() } else { relayoutForNewSize() }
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

    /// Snapshot is what the conversation reads of the model.
    struct Snapshot {
        var rows: [TranscriptRow]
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
