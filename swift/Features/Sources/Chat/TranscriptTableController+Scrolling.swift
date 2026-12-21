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

    /// Restores the anchor among rows that changed from old: when the change took its row away, as
    /// hiding the work of the agent takes the tools, the first row after it that stayed comes to the
    /// top of the view, so the reader goes on from where they read.
    func restore(_ anchor: Anchor, leaving old: RowList) {
        if document.index(of: anchor.id) != nil {
            restore(anchor)
            return
        }
        guard let start = old.firstIndex(where: { $0.id == anchor.id }) else { return }
        for row in old[start...] {
            if let index = document.index(of: row.id) {
                scroll(to: document.offsets[index])
                return
            }
        }
    }

    /// How far the bottom of the conversation is below the bottom of the view.
    var distanceToBottom: CGFloat {
        document.frame.height + scrollView.contentInsets.bottom - scrollView.contentView.bounds.maxY
    }

    func scrollToBottom() {
        scroll(to: document.frame.height + scrollView.contentInsets.bottom - scrollView.contentView.bounds.height)
    }

    /// Whether the conversation follows its bottom as it changes: the reader follows it, and no
    /// gesture of theirs moves the view, nor the view eases after one. A gesture holds the rows the
    /// reader sees, even at the bottom, where the elastic edge would otherwise be pulled back under
    /// their fingers.
    var followsBottom: Bool { isPinned && !isReaderScrolling && ease == nil }

    /// Whether the reader follows the bottom after a move of theirs: within the distance that
    /// follows it, they do; a move up past it lets go. A move that does not go up keeps them
    /// following, however far the text written meanwhile took the bottom from the view.
    func notePin(step known: CGFloat? = nil) {
        let top = scrollView.contentView.bounds.minY
        let step = known ?? top - readerTop
        readerTop = top
        if known != nil, step < -0.5 {
            // A notch of a wheel or a key up is a move away from the bottom, however short: the text
            // written next would otherwise pull the reader back down.
            isPinned = false
        } else if distanceToBottom <= Size.followDistance {
            isPinned = true
        } else if step < -0.5 {
            isPinned = false
        }
    }

    func scroll(to offset: CGFloat) {
        let clip = scrollView.contentView
        var top = -scrollView.contentInsets.top
        var bottom = max(document.frame.height + scrollView.contentInsets.bottom - clip.bounds.height, top)
        if isReaderScrolling {
            // A gesture holding the view on an elastic edge keeps it there: the rows the reader sees
            // stay under their fingers rather than the edge snapping back.
            top = min(top, clip.bounds.minY)
            bottom = max(bottom, clip.bounds.minY)
        }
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
        let top = scrollView.contentView.bounds.minY
        // Where the view stood before this move: a wheel of a mouse moves it outside any gesture
        // and tells its move after, which is measured from there.
        topBeforeMove = viewTop
        viewTop = top
        // Outside a gesture, the view moves for the conversation, AppKit, the keys or a wheel, each
        // of which tells its own step: the next step of a gesture is measured from here.
        if !isReaderScrolling { readerTop = top }
        // How far the reader moved the view at its last move: a fast scroll looks further ahead. A
        // move of the conversation itself, rows coming above or an ease, is no step of theirs.
        let height = scrollView.contentView.bounds.height
        scrollStep = isAdjusting ? 0 : min(max(viewTop - topBeforeMove, -height), height)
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
        if followsBottom { scrollToBottom() }
    }

    /// A move of the reader, with the trackpad, the wheel, the scroller or the keys: it pins the
    /// conversation to the bottom or leaves it where they took it.
    @objc func readerDidScroll() {
        // Outside a gesture, the move told is the last one of the view: a wheel of a mouse, which
        // AppKit does not hold within a live scroll.
        readerDidScroll(by: isReaderScrolling ? nil : viewTop - topBeforeMove)
    }

    /// A move of the reader, by a step when the keys tell it: a move of theirs, with the keys too,
    /// takes the view from an ease still going.
    func readerDidScroll(by step: CGFloat?) {
        cancelEase()
        readerMoved = true
        olderPagesUnasked = 0
        notePin(step: step)
        loadOlderIfNear()
    }

    /// Follows the moves of the view, those of the reader's gestures apart, and its size.
    func observeScrolling() {
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(boundsDidChange), name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView)
        center.addObserver(
            self, selector: #selector(frameDidChange), name: NSView.frameDidChangeNotification, object: scrollView)
        center.addObserver(
            self, selector: #selector(readerDidScroll as () -> Void), name: NSScrollView.didLiveScrollNotification,
            object: scrollView
        )
        center.addObserver(
            self, selector: #selector(readerWillScroll), name: NSScrollView.willStartLiveScrollNotification,
            object: scrollView)
        center.addObserver(
            self, selector: #selector(readerDidEndScroll), name: NSScrollView.didEndLiveScrollNotification,
            object: scrollView)
    }

    @objc func readerWillScroll() {
        cancelEase()
        readerTop = scrollView.contentView.bounds.minY
        isReaderScrolling = true
    }

    /// The gesture ended, its momentum and elastic edge spent. A reader who follows the bottom,
    /// as their last move left them, eases to the very bottom, where the newest text shows; a view
    /// the gesture left past an edge, the conversation having changed under it, eases back to the
    /// edge, as the elastic edge of AppKit does.
    @objc func readerDidEndScroll() {
        isReaderScrolling = false
        guard abs(easeTarget - scrollView.contentView.bounds.minY) > 0.25 else {
            // Other rows lie under the pointer, which did not move: they say what they would click,
            // here or, when the view eases, once it stops.
            document.refreshPointer()
            return
        }
        ease?.timer.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: Self.easeStep, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.stepEase() }
        }
        ease = Ease(timer: timer, offset: scrollView.contentView.bounds.minY, began: .now)
    }

    /// Ease is a move of the view to its target after a gesture: what moves it a step a frame, and
    /// where and when it started.
    struct Ease {
        let timer: Timer
        let offset: CGFloat
        let began: ContinuousClock.Instant
    }

    /// Where the view eases to after a gesture: the bottom, which moves as text is written, for a
    /// reader who follows it; the nearest edge otherwise.
    private var easeTarget: CGFloat {
        guard !isPinned else { return bottomOffset }
        return min(max(scrollView.contentView.bounds.minY, -scrollView.contentInsets.top), bottomOffset)
    }

    /// Moves the view a frame further, easing out, until it reaches its target.
    private func stepEase() {
        guard !isReaderScrolling, let ease else {
            stopEase()
            return
        }
        let clip = scrollView.contentView
        let progress = min((ContinuousClock.now - ease.began) / .seconds(Motion.quickDuration), 1)
        let eased = 1 - pow(1 - progress, 3)
        let offset = ease.offset + (easeTarget - ease.offset) * eased
        isAdjusting = true
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: offset))
        scrollView.reflectScrolledClipView(clip)
        isAdjusting = false
        if progress >= 1 { stopEase() }
    }

    /// Lets go of an ease where the view stands, which the reader moved.
    func cancelEase() {
        guard let ease else { return }
        ease.timer.invalidate()
        self.ease = nil
        readerTop = scrollView.contentView.bounds.minY
    }

    private func stopEase() {
        ease?.timer.invalidate()
        ease = nil
        // Text written during the last step is followed at once.
        if followsBottom { scrollToBottom() }
        readerTop = scrollView.contentView.bounds.minY
        // The ease took other rows under the pointer, which did not move.
        document.refreshPointer()
    }

    /// How often the view moves as it eases: the frames of a 120 Hz screen.
    static let easeStep: TimeInterval = 1.0 / 120

    /// The offset of the view at the bottom of the conversation.
    var bottomOffset: CGFloat {
        let top = -scrollView.contentInsets.top
        return max(document.frame.height + scrollView.contentInsets.bottom - scrollView.contentView.bounds.height, top)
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
