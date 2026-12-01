#if os(macOS)
    import AppKit
    import Carbon.HIToolbox
    import SwiftUI

    /// TableListSwipe follows a swipe of two fingers across a row of a TableList: the row follows the
    /// fingers toward the leading edge and uncovers the round buttons of its actions, then stays open
    /// once past half of them, or closes. A swipe never runs an action, however far it goes: a button
    /// does, once clicked, and the row closes.
    ///
    /// A gesture is a swipe once it moved far enough and mostly sideways, toward opening a closed
    /// row; until then the list scrolls as it does. The row open closes on a vertical scroll, a
    /// scroll of the mouse wheel, a click elsewhere, a change of the rows, or Escape, which it keeps
    /// from reaching any other view.
    @MainActor
    final class TableListSwipe {
        /// The distance the fingers move before a gesture is told a swipe or a scroll.
        static let threshold: CGFloat = 6
        /// How much more a swipe moves sideways than vertically.
        static let dominance: CGFloat = 2
        /// The time of the row settling open or closed: that of the quick spring.
        static let duration: TimeInterval = 0.2

        /// Gesture is what a gesture of the trackpad turned out to be.
        enum Gesture: Equatable {
            /// No gesture, or one the list scrolls with.
            case idle
            /// A gesture that has not moved far enough to tell, the fingers' motion so far.
            case pending(row: Int, sideways: CGFloat, vertical: CGFloat)
            /// A swipe the row follows.
            case tracking
            /// A swipe whose fingers left: what it carries on with stays with it.
            case coasting
        }

        private weak var table: NSTableView?
        private let actions: (Int) -> [TableListAction]
        /// Whether the row slides open and closed, as the Animations setting and the Mac allow.
        var animates = true
        /// The row whose actions show, open or being swiped.
        private(set) var row: Int?
        /// What the gesture of the trackpad turned out to be.
        private(set) var gesture = Gesture.idle
        private weak var openView: TableListRowView?
        /// The beginning of the gesture the swipe holds until it tells what the gesture is.
        private var began: NSEvent?
        private var offset: CGFloat = 0
        private var start: CGFloat = 0
        private var translation: CGFloat = 0
        private var width: CGFloat = 0
        private var monitors: [Any] = []
        /// Whether it watches the clicks and the keys, while a row is open.
        var isWatching: Bool { !monitors.isEmpty }
        private var clipObserver: NSObjectProtocol?
        private var scrollingObservers: [NSObjectProtocol] = []
        /// Whether the list moves, from the start of a scroll to the end of its fling.
        private(set) var isListMoving = false

        /// TableListSwipe swipes the rows of table, whose actions gives by row.
        init(table: NSTableView, actions: @escaping (Int) -> [TableListAction]) {
            self.table = table
            self.actions = actions
        }

        /// fingers is the motion of the fingers that event tells, sideways then vertically, whichever
        /// way the Mac scrolls.
        static func fingers(of event: NSEvent) -> (sideways: CGFloat, vertical: CGFloat) {
            fingers(
                deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                inverted: event.isDirectionInvertedFromDevice)
        }

        /// fingers is the motion of the fingers that the deltas of a scroll tell, negative toward the
        /// leading edge and the top: the deltas follow the fingers when the Mac scrolls naturally,
        /// inverted, and go against them otherwise.
        static func fingers(deltaX: CGFloat, deltaY: CGFloat, inverted: Bool) -> (sideways: CGFloat, vertical: CGFloat)
        {
            let sign: CGFloat = inverted ? 1 : -1
            return (deltaX * sign, deltaY * sign)
        }

        /// Route is where a scroll over a row goes.
        enum Route: Equatable {
            /// The swipe takes it.
            case swipe
            /// The list scrolls with it.
            case list
            /// The list scrolls with the gesture that began with began, which the swipe held while it
            /// could not tell, then with then, the event that told, when it is not began: the list
            /// follows the rest of the gesture on its own from then on.
            case listFrom(began: NSEvent, then: NSEvent?)
        }

        /// handle follows event, a scroll over a row of the table, and tells whether it moved a row
        /// rather than the list.
        func handle(_ event: NSEvent) -> Bool {
            route(event) == .swipe
        }

        /// route follows event, a scroll over a row of the table, and tells where it goes.
        ///
        /// The list follows a gesture of the trackpad on its own once it saw it begin, out of the main
        /// thread: the swipe holds the beginning of each gesture until it tells a swipe from a scroll,
        /// then hands it to the list when it is a scroll. It holds the fingers resting too, which
        /// would hand the gesture to the list before it moves.
        func route(_ event: NSEvent) -> Route {
            observeScrolling()
            if event.phase.isEmpty && event.momentumPhase.isEmpty {
                // A scroll without phases, a mouse wheel, or the trackpad once an end was lost.
                endLostGesture()
                close(animated: true)
                return .list
            }
            if event.phase.contains(.mayBegin) {
                endLostGesture()
                return rest(event)
            }
            if event.phase.contains(.began) {
                endLostGesture()
                return begin(event)
            }
            if !event.phase.isEmpty {
                return follow(event)
            }
            guard gesture == .coasting else { return .list }
            if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) { gesture = .idle }
            return .swipe
        }

        private func begin(_ event: NSEvent) -> Route {
            guard let table else { return .list }
            let index = table.row(at: table.convert(event.locationInWindow, from: nil))
            guard index >= 0, !actions(index).isEmpty else {
                close(animated: true)
                gesture = .idle
                return .list
            }
            began = event
            let fingers = Self.fingers(of: event)
            gesture = .pending(row: index, sideways: fingers.sideways, vertical: fingers.vertical)
            return decide(event)
        }

        private func follow(_ event: NSEvent) -> Route {
            let fingers = Self.fingers(of: event)
            switch gesture {
            case .pending(let index, let sideways, let vertical):
                if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                    // The fingers left before moving enough: the gesture was nothing.
                    gesture = .idle
                    began = nil
                    return .swipe
                }
                gesture = .pending(
                    row: index, sideways: sideways + fingers.sideways, vertical: vertical + fingers.vertical)
                return decide(event)
            case .tracking:
                if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                    settle()
                    gesture = .coasting
                } else {
                    translation += fingers.sideways
                    move(to: SwipeLayout.offset(from: start, by: translation, width: width), animated: false)
                }
                return .swipe
            case .idle, .coasting:
                return .list
            }
        }

        /// decide tells a pending gesture a swipe, a scroll, or neither yet, once event moved it: it
        /// starts the swipe, or hands the gesture to the list.
        private func decide(_ event: NSEvent) -> Route {
            guard case .pending(let index, let sideways, let vertical) = gesture else { return .list }
            // A gesture with some vertical motion is a scroll at once, so the list scrolls without
            // waiting; a swipe goes clearly sideways, far enough.
            if vertical != 0, abs(vertical) * Self.dominance >= abs(sideways) {
                return handToList(after: event)
            }
            guard abs(sideways) >= Self.threshold, abs(sideways) > Self.dominance * abs(vertical) else {
                return .swipe
            }
            // A closed row opens toward the leading edge only; an open one follows either way.
            guard index == row || sideways < 0 else { return handToList(after: event) }
            if index != row || openView?.strip == nil {
                close(animated: true)
                guard reveal(index) else { return handToList(after: event) }
            }
            gesture = .tracking
            began = nil
            start = offset
            translation = sideways
            move(to: SwipeLayout.offset(from: start, by: translation, width: width), animated: false)
            return .swipe
        }

        /// handToList gives the gesture held to the list, from its beginning to event, the one that
        /// told it, and closes the row open.
        private func handToList(after event: NSEvent) -> Route {
            gesture = .idle
            close(animated: true)
            defer { began = nil }
            guard let began else { return .list }
            return .listFrom(began: began, then: event === began ? nil : event)
        }

        /// rest routes event, the fingers resting on the trackpad. The list stops a fling with them:
        /// it gets them over a row without actions, or while it moves; otherwise the swipe holds them,
        /// which would hand the gesture to the list before it moves.
        private func rest(_ event: NSEvent) -> Route {
            guard let table, !isListMoving else { return .list }
            let index = table.row(at: table.convert(event.locationInWindow, from: nil))
            return index >= 0 && !actions(index).isEmpty ? .swipe : .list
        }

        /// endLostGesture settles a swipe whose end never came.
        private func endLostGesture() {
            if gesture == .tracking { settle() }
            gesture = .idle
            began = nil
        }

        /// open shows the actions of the row index at once, as a swipe past half of them leaves them.
        func open(_ index: Int, animated: Bool) {
            if index != row || openView?.strip == nil {
                close(animated: false)
                guard reveal(index) else { return }
            }
            move(to: -width, animated: animated)
            watch()
        }

        /// close hides the actions shown, and puts the row back in its place.
        func close(animated: Bool) {
            guard row != nil else { return }
            let view = openView
            forget()
            guard let view else { return }
            slide(view, to: 0, animated: animated) { [weak view] in
                if view?.contentOffset == 0 { view?.strip = nil }
            }
        }

        /// rowViewLeft forgets the row open when view, its row view, is given to another row.
        func rowViewLeft(_ view: TableListRowView) {
            if view === openView { forget() }
        }

        /// tearDown stops watching the events, as the list leaves.
        func tearDown() {
            forget()
            if let clipObserver { NotificationCenter.default.removeObserver(clipObserver) }
            clipObserver = nil
            for observer in scrollingObservers { NotificationCenter.default.removeObserver(observer) }
            scrollingObservers = []
        }

        private func forget() {
            row = nil
            openView = nil
            offset = 0
            if gesture == .tracking { gesture = .idle }
            unwatch()
        }

        /// reveal lays the strip of the actions of the row index behind its cell.
        private func reveal(_ index: Int) -> Bool {
            guard let view = rowView(index) else { return false }
            let rowActions = actions(index)
            width = SwipeLayout.width(count: rowActions.count)
            let strip = NSHostingView(
                rootView: SwipeActionStrip(actions: rowActions) { [weak self] in self?.close(animated: true) })
            strip.sizingOptions = []
            view.stripWidth = width
            view.strip = strip
            view.contentOffset = 0
            row = index
            openView = view
            offset = 0
            observeClip()
            return true
        }

        private func settle() {
            if SwipeLayout.isOpen(at: offset, width: width) {
                move(to: -width, animated: true)
                watch()
            } else {
                close(animated: true)
            }
        }

        private func move(to target: CGFloat, animated: Bool) {
            offset = target
            guard let view = openView else { return }
            slide(view, to: target, animated: animated, completion: nil)
        }

        private func slide(
            _ view: TableListRowView, to target: CGFloat, animated: Bool,
            completion: (@MainActor @Sendable () -> Void)?
        ) {
            let animated = animated && animates
            NSAnimationContext.runAnimationGroup { context in
                context.duration = animated ? Self.duration : 0
                context.allowsImplicitAnimation = animated
                view.contentOffset = target
                view.layoutSubtreeIfNeeded()
            } completionHandler: {
                MainActor.assumeIsolated { completion?() }
            }
        }

        private func rowView(_ index: Int) -> TableListRowView? {
            guard let table, index >= 0, index < table.numberOfRows else { return nil }
            return table.rowView(atRow: index, makeIfNecessary: false) as? TableListRowView
        }
    }

    extension TableListSwipe {
        /// observeScrolling follows whether the list moves, which its scroll view tells.
        func observeScrolling() {
            guard scrollingObservers.isEmpty, let scrollView = table?.enclosingScrollView else { return }
            let center = NotificationCenter.default
            scrollingObservers = [
                center.addObserver(
                    forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: .main
                ) { [weak self] _ in MainActor.assumeIsolated { self?.isListMoving = true } },
                center.addObserver(
                    forName: NSScrollView.didEndLiveScrollNotification, object: scrollView, queue: .main
                ) { [weak self] _ in MainActor.assumeIsolated { self?.isListMoving = false } },
            ]
        }

        /// observeClip closes the row open when the list scrolls by another way than the trackpad,
        /// a mouse wheel or the scroller, which the row never sees.
        private func observeClip() {
            guard clipObserver == nil, let clip = table?.enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            clipObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.row != nil, self.gesture == .idle || self.gesture == .coasting else { return }
                    self.close(animated: false)
                }
            }
        }

        /// watch closes the row open at the first click outside its strip, and on Escape, which it
        /// keeps from reaching any other view.
        private func watch() {
            guard monitors.isEmpty else { return }
            let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            if let monitor = NSEvent.addLocalMonitorForEvents(
                matching: clicks,
                handler: { [weak self] event in
                    MainActor.assumeIsolated { self?.clicked(event) }
                    return event
                })
            {
                monitors.append(monitor)
            }
            if let monitor = NSEvent.addLocalMonitorForEvents(
                matching: .keyDown,
                handler: { [weak self] event in
                    let taken = MainActor.assumeIsolated { self?.pressed(event) == true }
                    return taken ? nil : event
                })
            {
                monitors.append(monitor)
            }
        }

        private func unwatch() {
            for monitor in monitors { NSEvent.removeMonitor(monitor) }
            monitors = []
        }

        /// clicked closes the row open unless event clicks its strip.
        func clicked(_ event: NSEvent) {
            guard row != nil else { return }
            guard let strip = openView?.strip, let window = strip.window, event.windowNumber == window.windowNumber,
                strip.bounds.contains(strip.convert(event.locationInWindow, from: nil))
            else {
                close(animated: true)
                return
            }
        }

        /// pressed closes the row open on Escape, and tells whether it took the key.
        func pressed(_ event: NSEvent) -> Bool {
            guard row != nil, Int(event.keyCode) == kVK_Escape, let window = table?.window,
                event.windowNumber == window.windowNumber
            else { return false }
            close(animated: true)
            return true
        }
    }
#endif
