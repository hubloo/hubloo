#if os(macOS)
    import AppKit
    import Carbon.HIToolbox
    import SwiftUI
    import Testing

    @testable import DesignSystem

    /// SwipeHarness hosts a TableList of sixty rows in a window never shown, and makes the scrolls of
    /// the trackpad that reach its rows.
    @MainActor
    private final class SwipeHarness {
        let window: NSWindow
        let hosting: NSView
        let table: TableListTableView
        var swipe: TableListSwipe {
            guard let swipe = table.swipe else { preconditionFailure("a TableList swipes its rows") }
            return swipe
        }

        init(withActions: Bool = true) {
            let ids = (0..<60).map { "row\($0)" }
            let list = TableList(
                ids.map { TableListItem(id: $0, shape: 0) },
                swipeActions: { _ in
                    guard withActions else { return [] }
                    return [
                        TableListAction(id: "read", title: "Read", symbol: .markRead, tint: .gray) {},
                        TableListAction(
                            id: "delete", title: "Delete", symbol: .trash, tint: .red, isDestructive: true
                        ) {},
                    ]
                },
                row: { id in
                    Text(verbatim: id).frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
                })
            let hosting = NSHostingView(rootView: list.frame(width: 300, height: 400))
            hosting.frame = NSRect(x: 0, y: 0, width: 300, height: 400)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            self.window = window
            self.hosting = hosting
            guard let table = Self.find(in: hosting) else { preconditionFailure("a TableList holds a table") }
            self.table = table
            draw()
        }

        static func find(in view: NSView) -> TableListTableView? {
            if let table = view as? TableListTableView { return table }
            return view.subviews.lazy.compactMap { find(in: $0) }.first
        }

        func draw() {
            table.layoutSubtreeIfNeeded()
            table.enclosingScrollView?.layoutSubtreeIfNeeded()
            if let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            }
        }

        func point(ofRow index: Int) -> NSPoint {
            let rect = table.rect(ofRow: index)
            return table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        }

        func rowView(_ index: Int) -> TableListRowView? {
            table.rowView(atRow: index, makeIfNecessary: false) as? TableListRowView
        }

        func scroll(to offset: CGFloat) {
            guard let scrollView = table.enclosingScrollView else { return }
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            draw()
        }

        /// swipe moves the fingers over the row index by steps, sideways, as the trackpad does, and
        /// tells which events moved a row rather than the list.
        @discardableResult
        func swipe(row index: Int, by steps: [Int32], vertically: Int32 = 0, ends: Bool = true) -> [Bool] {
            let point = point(ofRow: index)
            var handled = [swipe.handle(event(.began, sideways: steps.first ?? 0, vertical: vertically, at: point))]
            for step in steps.dropFirst() {
                handled.append(swipe.handle(event(.changed, sideways: step, vertical: vertically, at: point)))
            }
            if ends { handled.append(swipe.handle(event(.ended, sideways: 0, vertical: 0, at: point))) }
            return handled
        }
    }

    private enum Phase { case mayBegin, began, changed, ended }
    private enum Momentum { case began, changed, ended }

    /// event is a scroll of the trackpad at point of the window, by sideways and vertical, in the phase given;
    /// without phase nor momentum, a scroll of a mouse wheel.
    private func event(
        _ phase: Phase?, momentum: Momentum? = nil, sideways: Int32, vertical: Int32, at point: NSPoint
    ) -> NSEvent {
        guard
            let scroll = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: vertical, wheel2: sideways,
                wheel3: 0)
        else {
            preconditionFailure("a scroll event")
        }
        scroll.setIntegerValueField(.scrollWheelEventIsContinuous, value: phase == nil && momentum == nil ? 0 : 1)
        scroll.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(vertical))
        scroll.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(sideways))
        scroll.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(vertical))
        scroll.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(sideways))
        let phases: [Phase: Int64] = [.mayBegin: 128, .began: 1, .changed: 2, .ended: 4]
        scroll.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.flatMap { phases[$0] } ?? 0)
        let momenta: [Momentum: Int64] = [.began: 1, .changed: 2, .ended: 3]
        scroll.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum.flatMap { momenta[$0] } ?? 0)
        let height = NSScreen.screens.first?.frame.maxY ?? 0
        scroll.location = CGPoint(x: point.x, y: height - point.y)
        guard let event = NSEvent(cgEvent: scroll) else { preconditionFailure("a scroll event") }
        return event
    }

    /// The delta of the fingers moving toward the leading edge by distance, whichever way the
    /// synthesized events scroll: it follows the fingers when they scroll naturally, and goes against
    /// them otherwise.
    @MainActor private func leading(_ distance: Int32) -> Int32 {
        event(.changed, sideways: 1, vertical: 0, at: .zero).isDirectionInvertedFromDevice ? -distance : distance
    }

    @MainActor @Suite(.serialized) struct TableListSwipeTests {
        @Test func theListKeepsScrollingOffTheMainThread() {
            #expect(TableListTableView.isCompatibleWithResponsiveScrolling)
            let selector = #selector(NSView.scrollWheel(with:))
            #expect(
                TableListTableView.instanceMethod(for: selector) == NSTableView.instanceMethod(for: selector),
                "the table reads no scroll itself")
        }

        @Test func aRowKeepsItsMarginAboveAndBelow() {
            let harness = SwipeHarness()
            #expect(harness.table.rect(ofRow: 0).height == 44 + 2 * Spacing.rowMargin)
        }

        @Test func theScrollsOverARowReachItsSwipe() throws {
            let harness = SwipeHarness()
            let view = try #require(harness.rowView(2))
            let point = harness.point(ofRow: 2)
            // A swipe takes every event of its gesture: none goes on to the list, whose scrolling
            // would wait for the next ones.
            view.scrollWheel(with: event(.began, sideways: leading(3), vertical: 0, at: point))
            for _ in 0..<6 { view.scrollWheel(with: event(.changed, sideways: leading(20), vertical: 0, at: point)) }
            view.scrollWheel(with: event(.ended, sideways: 0, vertical: 0, at: point))

            #expect(harness.swipe.gesture == .coasting)
            #expect(harness.swipe.row == 2)
        }

        @Test func aSwipeTowardTheLeadingEdgeOpensTheRow() throws {
            let harness = SwipeHarness()
            let handled = harness.swipe(row: 2, by: [leading(3)] + Array(repeating: leading(20), count: 6))

            #expect(handled.allSatisfy { $0 }, "the swipe holds the gesture from its beginning")
            #expect(harness.swipe.row == 2)
            let view = try #require(harness.rowView(2))
            #expect(view.strip != nil)
            #expect(view.contentOffset == -SwipeLayout.width(count: 2))
            #expect(harness.swipe.isWatching)
        }

        @Test func aShortSwipeClosesAgain() {
            let harness = SwipeHarness()
            harness.swipe(row: 2, by: [leading(3), leading(6)])

            #expect(harness.swipe.row == nil)
            #expect(!harness.swipe.isWatching)
        }

        @Test func aVerticalScrollWithASidewaysJitterScrollsTheList() {
            let harness = SwipeHarness()
            let point = harness.point(ofRow: 2)
            let began = event(.began, sideways: leading(2), vertical: 1, at: point)
            let route = harness.swipe.route(began)
            var handled: [Bool] = []
            for _ in 0..<8 {
                handled.append(harness.swipe.handle(event(.changed, sideways: 0, vertical: -12, at: point)))
            }

            #expect(route == .listFrom(began: began, then: nil), "the list scrolls from the beginning of the gesture")
            #expect(handled.allSatisfy { !$0 })
            #expect(harness.swipe.row == nil)
            #expect(harness.swipe.gesture == .idle)
        }

        @Test func aSwipeTowardTheTrailingEdgeLeavesAClosedRow() {
            let harness = SwipeHarness()
            let handled = harness.swipe(row: 2, by: [leading(-3), leading(-20), leading(-20)])

            #expect(handled == [true, false, false, false], "held until told, then given to the list")
            #expect(harness.swipe.row == nil)
        }

        @Test func aMostlySidewaysGestureIsNotASwipeUnlessClearlySo() {
            let harness = SwipeHarness()
            let handled = harness.swipe(row: 2, by: [leading(5), leading(5)], vertically: 4)

            #expect(handled.allSatisfy { !$0 })
            #expect(harness.swipe.row == nil)
        }

        @Test func theMomentumOfASwipeStaysWithIt() {
            let harness = SwipeHarness()
            let point = harness.point(ofRow: 1)
            harness.swipe(row: 1, by: [leading(3)] + Array(repeating: leading(20), count: 5))

            #expect(harness.swipe.handle(event(nil, momentum: .began, sideways: leading(5), vertical: 0, at: point)))
            #expect(harness.swipe.handle(event(nil, momentum: .changed, sideways: leading(3), vertical: 0, at: point)))
            #expect(harness.swipe.handle(event(nil, momentum: .ended, sideways: 0, vertical: 0, at: point)))
            #expect(harness.swipe.row == 1)
            #expect(
                harness.swipe.handle(event(.mayBegin, sideways: 0, vertical: 0, at: point)),
                "the fingers resting are held")
            #expect(!harness.swipe.handle(event(.began, sideways: 0, vertical: -8, at: point)))
            #expect(harness.swipe.row == nil, "a vertical scroll closes the row")
        }

        @Test func aMouseWheelClosesTheRowOpen() {
            let harness = SwipeHarness()
            harness.swipe.open(0, animated: false)

            #expect(!harness.swipe.handle(event(nil, sideways: 0, vertical: -3, at: harness.point(ofRow: 3))))
            #expect(harness.swipe.row == nil)
            #expect(harness.rowView(0)?.contentOffset == 0)
        }

        @Test func aSwipeWhoseEndIsLostLeavesNoTracking() {
            let harness = SwipeHarness()
            harness.swipe(row: 1, by: [leading(3), leading(40), leading(40)], ends: false)
            #expect(harness.swipe.gesture == .tracking)

            #expect(!harness.swipe.handle(event(nil, sideways: 0, vertical: -3, at: harness.point(ofRow: 1))))

            #expect(harness.swipe.gesture == .idle)
        }

        @Test func aScrollOfTheListClosesTheRowAndItsViewServesAnotherRow() throws {
            let harness = SwipeHarness()
            harness.swipe.open(0, animated: false)

            harness.scroll(to: 1_500)
            #expect(harness.swipe.row == nil)
            harness.scroll(to: 0)
            harness.swipe(row: 0, by: [leading(3)] + Array(repeating: leading(20), count: 6))

            #expect(harness.swipe.row == 0)
            #expect(try #require(harness.rowView(0)).strip != nil, "the buttons come back with the row")
        }

        @Test func aClickElsewhereClosesTheRowAndOneOnItsButtonsDoesNot() throws {
            let harness = SwipeHarness()
            harness.swipe.open(1, animated: false)
            let strip = try #require(harness.rowView(1)?.strip)
            let inside = strip.convert(NSPoint(x: strip.bounds.midX, y: strip.bounds.midY), to: nil)

            harness.swipe.clicked(mouseDown(at: inside, in: harness.window))
            #expect(harness.swipe.row == 1)
            harness.swipe.clicked(mouseDown(at: harness.point(ofRow: 5), in: harness.window))
            #expect(harness.swipe.row == nil)
            #expect(!harness.swipe.isWatching)
        }

        @Test func theFingersMovingLeftAreNegativeWhicheverWayTheMacScrolls() {
            // Scrolling naturally, the deltas follow the fingers; otherwise they go against them.
            #expect(TableListSwipe.fingers(deltaX: -10, deltaY: 4, inverted: true) == (-10, 4))
            #expect(TableListSwipe.fingers(deltaX: 10, deltaY: -4, inverted: false) == (-10, 4))
        }

        @Test func theEventThatToldAScrollGoesToTheListAfterItsBeginning() {
            let harness = SwipeHarness()
            let point = harness.point(ofRow: 3)
            let began = event(.began, sideways: leading(2), vertical: 0, at: point)
            let told = event(.changed, sideways: 0, vertical: -12, at: point)

            #expect(harness.swipe.route(began) == .swipe, "too little to tell")
            #expect(harness.swipe.route(told) == .listFrom(began: began, then: told))
            #expect(harness.swipe.route(event(.changed, sideways: 0, vertical: -12, at: point)) == .list)
        }

        @Test func restingFingersReachTheListWhileItMovesOrHasNoActions() {
            let harness = SwipeHarness()
            let point = harness.point(ofRow: 3)
            #expect(harness.swipe.route(event(.mayBegin, sideways: 0, vertical: 0, at: point)) == .swipe)
            let scrollView = harness.table.enclosingScrollView
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
            #expect(harness.swipe.isListMoving)

            #expect(
                harness.swipe.route(event(.mayBegin, sideways: 0, vertical: 0, at: point)) == .list,
                "the fingers stop the fling")
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
            #expect(harness.swipe.route(event(.mayBegin, sideways: 0, vertical: 0, at: point)) == .swipe)

            let plain = SwipeHarness(withActions: false)
            #expect(
                plain.swipe.route(event(.mayBegin, sideways: 0, vertical: 0, at: plain.point(ofRow: 3))) == .list)
        }

        @Test func escapeClosesTheRowAndGoesNoFurther() {
            let harness = SwipeHarness()
            harness.swipe.open(1, animated: false)

            #expect(!harness.swipe.pressed(key(kVK_ANSI_A, in: harness.window)))
            #expect(harness.swipe.row == 1)
            #expect(harness.swipe.pressed(key(kVK_Escape, in: harness.window)))
            #expect(harness.swipe.row == nil)
            #expect(!harness.swipe.pressed(key(kVK_Escape, in: harness.window)), "a closed row lets Escape go")
        }

        @Test func escapeInAnotherWindowLeavesTheRowOpen() {
            let harness = SwipeHarness()
            let other = SwipeHarness(withActions: false)
            harness.swipe.open(1, animated: false)

            #expect(!harness.swipe.pressed(key(kVK_Escape, in: other.window)))
            #expect(harness.swipe.row == 1)
        }

        @Test func theListLeavingStopsWatchingTheEvents() {
            let harness = SwipeHarness()
            harness.swipe.open(1, animated: false)
            #expect(harness.swipe.isWatching)

            harness.swipe.tearDown()

            #expect(!harness.swipe.isWatching)
        }
    }

    @MainActor private func mouseDown(at point: NSPoint, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1) ?? NSEvent()
    }

    @MainActor private func key(_ code: Int, in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))
            ?? NSEvent()
    }
#endif
