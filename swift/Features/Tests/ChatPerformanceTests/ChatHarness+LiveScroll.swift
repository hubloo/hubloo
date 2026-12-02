import AppKit
import XCTest

@testable import Chat

/// FrameShift is how one frame of a scroll of the reader moved the conversation: how far they
/// asked, how far the view went, and how far the row at the top of the view moved on screen.
struct FrameShift {
    let asked: CGFloat
    let viewMoved: CGFloat
    let rowMoved: CGFloat?

    /// How far the frame moved the conversation past what the reader asked.
    var extra: CGFloat {
        max(abs(viewMoved - asked), rowMoved.map { abs(-$0 - asked) } ?? 0)
    }
}

/// The scroll of the reader as AppKit runs it, a gesture and its momentum: the live scroll starts,
/// the view moves by the delta of each frame, within the ends of the conversation, then the live
/// scroll ends. The window of the harness is on no screen, where AppKit refuses its scroll events:
/// the harness moves the view and posts the notifications as the scroll view does.
extension ChatHarness {
    /// A fling down: fast first, slowing frame by frame, as the momentum of a trackpad.
    static func fling(from speed: CGFloat, frames count: Int) -> [CGFloat] {
        (0..<count).map { index in max(speed * pow(0.93, CGFloat(index)), 1) }
    }

    /// Scrolls by each delta, a frame each, inside one live scroll, the conversation drawing
    /// between frames, and returns how each frame moved it. Each frame also runs what the
    /// conversation does on its own meanwhile: rows laid out in the background landing, the text
    /// being written.
    func liveScroll(_ deltas: [CGFloat], during frame: (Int) -> Void = { _ in }) -> [FrameShift] {
        guard let scrollView, let document else { return [] }
        let clip = scrollView.contentView
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        var shifts: [FrameShift] = []
        for (index, delta) in deltas.enumerated() {
            let before = clip.bounds.minY
            // The row at the top of the view: a text growing in view moves the rows below it.
            let watched = document.index(at: max(before + 1, 0)).map { document.ids[$0] }
            let rowBefore = watched.flatMap { id in document.index(of: id).map { document.offsets[$0] - before } }
            let top = -scrollView.contentInsets.top
            let bottom = max(document.frame.height + scrollView.contentInsets.bottom - clip.bounds.height, top)
            // Past the bottom the view gives way by a share of the delta, as the elastic edge of
            // AppKit does, and comes back once the deltas are spent.
            let target =
                before + delta > bottom
                ? min(before + (before >= bottom ? delta * Self.elasticity : bottom - before), bottom + Self.overscroll)
                : max(before + delta, top)
            clip.scroll(to: CGPoint(x: 0, y: target))
            scrollView.reflectScrolledClipView(clip)
            // A gesture that does not move the view, fingers resting, tells nothing.
            if target != before {
                NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scrollView)
            }
            frame(index)
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.004))
            drawFrame()
            let after = clip.bounds.minY
            let rowAfter = watched.flatMap { id in document.index(of: id).map { document.offsets[$0] - after } }
            var rowMoved: CGFloat?
            if let rowBefore, let rowAfter { rowMoved = rowAfter - rowBefore }
            shifts.append(FrameShift(asked: target - before, viewMoved: after - before, rowMoved: rowMoved))
        }
        // The elastic edge comes back to the bottom, still within the live scroll, in a bounded
        // number of frames: a view held away from it never hangs the test.
        var easing = 0
        while clip.bounds.minY > maxScroll + 0.5, easing < Self.easeFrameLimit {
            easing += 1
            let before = clip.bounds.minY
            let target = max(maxScroll, before - max((before - maxScroll) * 0.35, 1))
            clip.scroll(to: CGPoint(x: 0, y: target))
            scrollView.reflectScrolledClipView(clip)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scrollView)
            frame(deltas.count + shifts.count)
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.004))
            drawFrame()
            shifts.append(FrameShift(asked: target - before, viewMoved: clip.bounds.minY - before, rowMoved: nil))
        }
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        settle(frames: 2)
        return shifts
    }

    /// The share of a delta past the bottom the elastic edge follows, and how far it goes at most.
    static let elasticity: CGFloat = 0.3
    static let overscroll: CGFloat = 80

    /// The offset of the view at the bottom of the conversation.
    var maxScroll: CGFloat {
        guard let scrollView, let document else { return 0 }
        let top = -scrollView.contentInsets.top
        return max(document.frame.height + scrollView.contentInsets.bottom - scrollView.contentView.bounds.height, top)
    }
}
