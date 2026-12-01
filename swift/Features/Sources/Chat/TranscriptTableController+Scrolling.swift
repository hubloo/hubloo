import AppKit
import Composer
import DesignSystem
import Kit
import SwiftUI

extension TranscriptTableController {
    /// Anchor is the row at the top of the view and how far into it the view starts.
    struct Anchor {
        let id: String
        let offset: CGFloat
    }

    func captureAnchor() -> Anchor? {
        let top = scrollView.contentView.bounds.minY
        guard let index = document.index(at: max(top, 0)), rows.indices.contains(index) else { return nil }
        return Anchor(id: rows[index].id, offset: top - document.offsets[index])
    }

    func restore(_ anchor: Anchor) {
        guard let index = document.index(of: anchor.id) else { return }
        scroll(to: document.offsets[index] + anchor.offset)
    }

    /// How far the bottom of the conversation is below the bottom of the view.
    var distanceToBottom: CGFloat {
        document.frame.height + scrollView.contentInsets.bottom - scrollView.contentView.bounds.maxY
    }

    func scrollToBottom() {
        scroll(to: document.frame.height + scrollView.contentInsets.bottom - scrollView.contentView.bounds.height)
    }

    func scroll(to offset: CGFloat) {
        let clip = scrollView.contentView
        let top = -scrollView.contentInsets.top
        let bottom = max(document.frame.height + scrollView.contentInsets.bottom - clip.bounds.height, top)
        let target = min(max(offset, top), bottom)
        guard abs(clip.bounds.origin.y - target) > 0.25 else { return }
        isAdjusting = true
        clip.scroll(to: CGPoint(x: 0, y: target))
        scrollView.reflectScrolledClipView(clip)
        isAdjusting = false
    }

    /// Tiles the rows in view. A move the reader did not make, AppKit placing the view as it lays
    /// out, leaves a reader who follows the bottom at the bottom.
    @objc func boundsDidChange() {
        document.tile()
        // The rows coming near the view are laid out before they show.
        wake()
        guard !isAdjusting else { return }
        // The reader's own moves are told right after, in the same turn of the run loop.
        DispatchQueue.main.async { [weak self] in self?.settlePin() }
    }

    func settlePin() {
        if readerMoved {
            readerMoved = false
            return
        }
        if isPinned { scrollToBottom() }
    }

    /// A move of the reader, with the trackpad, the wheel, the scroller or the keys: it pins the
    /// conversation to the bottom or leaves it where they took it.
    @objc func readerDidScroll() {
        readerMoved = true
        olderPagesUnasked = 0
        isPinned = distanceToBottom <= Size.followDistance
        loadOlderIfNear()
    }

    /// Asks the service for older items when the reader nears the top of what it sent.
    func loadOlderIfNear() {
        let bounds = scrollView.contentView.bounds
        guard hidden.isEmpty, !isLoadingOlder, !isStopped, model.hasOlderItems,
            bounds.minY < bounds.height * Self.olderScreens, mayBringAnotherPage
        else { return }
        isLoadingOlder = true
        olderPagesUnasked += 1
        Task { [weak self] in
            await self?.model.loadOlder()
            self?.isLoadingOlder = false
            // A page may bring no row of its own, all its items those of sub-agents from a service
            // that pages every agent: the next one comes until rows fill the view above the reader.
            self?.loadOlderIfNear()
        }
    }

    /// Whether a page may come without a move of the reader: a few once rows show; while none of
    /// the conversation shows, pages that held none of its items keep coming, up to a bound.
    var mayBringAnotherPage: Bool {
        if olderPagesUnasked < Self.olderPagesAlone { return true }
        return !rows.contains(where: \.isItem) && olderPagesUnasked < Self.olderPagesWithoutRows
    }

    /// The most pages brought without a move of the reader while no row of the conversation shows:
    /// a service that pages every agent may send pages of sub-agents by the hundreds before them.
    static let olderPagesWithoutRows = 100

    /// How near the top of what the service sent, in heights of the view, the reader brings the
    /// page before it: the conversation fills the view, and a screen more, before they reach it.
    static let olderScreens: CGFloat = 2
    /// The most pages brought one after the other without a move of the reader: a session whose
    /// latest items are all its sub-agents' never downloads them all on its own.
    static let olderPagesAlone = 5
}
