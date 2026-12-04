#if canImport(AppKit)
    import AppKit
    import SwiftUI
    import Testing

    @testable import DesignSystem

    /// A press anywhere in the bubble of a composer out of its controls lands in its text, at the
    /// nearest place of the lines it shows.
    @MainActor
    @Suite struct CaretZoneTests {
        @Test func aPressBesideTheLinesLandsOnTheNearestPointOfThem() {
            let visible = CGRect(x: 0, y: 40, width: 300, height: 64)
            #expect(CaretZoneView.landing(of: CGPoint(x: -12, y: 60), in: visible) == CGPoint(x: 0, y: 60))
            #expect(CaretZoneView.landing(of: CGPoint(x: 340, y: 60), in: visible) == CGPoint(x: 300, y: 60))
            #expect(CaretZoneView.landing(of: CGPoint(x: 120, y: 10), in: visible) == CGPoint(x: 120, y: 41))
            #expect(CaretZoneView.landing(of: CGPoint(x: 120, y: 200), in: visible) == CGPoint(x: 120, y: 103))
            #expect(CaretZoneView.landing(of: CGPoint(x: 120, y: 60), in: visible) == CGPoint(x: 120, y: 60))
            #expect(
                CaretZoneView.landing(of: CGPoint(x: 5, y: 9), in: CGRect(x: 0, y: 0, width: 300, height: 0))
                    == CGPoint(x: 5, y: 1), "an empty view has one place")
        }

        @Test func theZoneTakesThePressesTheControlsOfTheBubbleLeave() throws {
            let bubble = Bubble()
            let text = try #require(bubble.textView)
            let lines = bubble.frame(of: text)
            #expect(bubble.hit(CGPoint(x: lines.minX - Spacing.l / 2, y: lines.midY)) is CaretZoneView, "beside")
            #expect(bubble.hit(CGPoint(x: lines.midX, y: lines.maxY + Spacing.m / 2)) is CaretZoneView, "above")
            #expect(bubble.hit(CGPoint(x: lines.maxX - 10, y: bubble.barY)) is CaretZoneView, "below, by the button")
            #expect(bubble.hit(CGPoint(x: lines.midX, y: lines.midY)) === text, "the text takes its own")
            #expect(!(bubble.hit(CGPoint(x: lines.minX + 30, y: bubble.barY)) is CaretZoneView), "the button its own")
        }

        @Test func aBubbleWithoutAnEditableTextLeavesThePressesThrough() throws {
            let dock = Bubble(hasText: false)
            #expect(dock.zone != nil)
            let bounds = try #require(dock.zone.map { dock.frame(of: $0) })
            #expect(!(dock.hit(CGPoint(x: bounds.minX + 4, y: bounds.midY)) is CaretZoneView))

            let disabled = Bubble(isDisabled: true)
            let text = try #require(disabled.textView)
            let lines = disabled.frame(of: text)
            #expect(!(disabled.hit(CGPoint(x: lines.minX - Spacing.l / 2, y: lines.midY)) is CaretZoneView))
        }

        @Test func aPressInTheMarginPutsTheCaretAtTheNearestPlaceOfTheText() throws {
            let bubble = Bubble(text: "first line\nsecond line")
            let text = try #require(bubble.textView)
            let lines = bubble.frame(of: text)
            let line = text.lineHeight
            // Beside the second line, on the left: its start.
            try bubble.press(at: CGPoint(x: lines.minX - Spacing.l / 2, y: lines.maxY - line * 1.5))
            #expect(bubble.window.firstResponder === text)
            #expect(text.selectedRange() == NSRange(location: 11, length: 0))
            // Beside the first line, on the right: its end.
            try bubble.press(at: CGPoint(x: lines.maxX + Spacing.m / 2, y: lines.maxY - line / 2))
            #expect(text.selectedRange() == NSRange(location: 10, length: 0))
            // Above the first line, at its left: the start of the text.
            try bubble.press(at: CGPoint(x: lines.minX + 1, y: lines.maxY + Spacing.m / 2))
            #expect(text.selectedRange() == NSRange(location: 0, length: 0))
            // Above the middle of the first line: the place under the pointer, not the start.
            let middle = text.characterIndexForInsertion(at: CGPoint(x: 20, y: line / 2))
            #expect((1..<10).contains(middle))
            try bubble.press(at: CGPoint(x: lines.minX + 20, y: lines.maxY + Spacing.m / 2))
            #expect(text.selectedRange() == NSRange(location: middle, length: 0))
            // Below the text, by the button: the end of the last line.
            try bubble.press(at: CGPoint(x: lines.maxX - 10, y: bubble.barY))
            #expect(text.selectedRange() == NSRange(location: 22, length: 0))
        }

        @Test func aDoubleClickInTheMarginSelectsAWordAndADragSelectsToThePointer() throws {
            let bubble = Bubble(text: "first line\nsecond line")
            let text = try #require(bubble.textView)
            let lines = bubble.frame(of: text)
            let line = text.lineHeight
            let second = lines.maxY - line * 1.5
            try bubble.press(at: CGPoint(x: lines.minX - Spacing.l / 2, y: second), clickCount: 2)
            #expect(text.selectedRange() == NSRange(location: 11, length: 6), "second")

            // From above the text to beside the end of its last line.
            try bubble.press(
                at: CGPoint(x: lines.minX + 1, y: lines.maxY + Spacing.m / 2),
                dragTo: [CGPoint(x: lines.midX, y: lines.maxY - line / 2), CGPoint(x: lines.maxX + 6, y: second)])
            #expect(text.selectedRange() == NSRange(location: 0, length: 22))

            // Shift extends the selection from its far end.
            text.setSelectedRange(NSRange(location: 6, length: 0))
            try bubble.press(at: CGPoint(x: lines.maxX + 6, y: second), modifiers: .shift)
            #expect(text.selectedRange() == NSRange(location: 6, length: 16))
        }

        @Test func aPressAboveAScrolledTextLandsOnItsFirstLineShown() throws {
            let all = (1...40).map { "line \($0)" }.joined(separator: "\n")
            let bubble = Bubble(text: all)
            let text = try #require(bubble.textView)
            text.scrollRangeToVisible(NSRange(location: (all as NSString).length, length: 0))
            let lines = bubble.frame(of: text.enclosingScrollView ?? text)
            try bubble.press(at: CGPoint(x: lines.minX + 1, y: lines.maxY + Spacing.m / 2))
            let firstShown = text.characterIndexForInsertion(at: CGPoint(x: 0, y: text.visibleRect.minY))
            #expect(firstShown > 0, "the text scrolled")
            #expect(text.selectedRange() == NSRange(location: firstShown, length: 0))
        }

        @Test func theZoneLeavesTheCornersOutOfTheRoundedBubble() throws {
            let bubble = Bubble()
            let zone = try #require(bubble.zone)
            let bounds = bubble.frame(of: zone)
            #expect(!(bubble.hit(CGPoint(x: bounds.minX + 1, y: bounds.maxY - 1)) is CaretZoneView), "a corner")
            #expect(bubble.hit(CGPoint(x: bounds.minX + 4, y: bounds.midY)) is CaretZoneView, "the side")
        }

        @Test func theMarginShowsTheIBeamAndTheControlsTheArrow() throws {
            let bubble = Bubble()
            let zone = try #require(bubble.zone)
            let text = try #require(bubble.textView)
            let lines = bubble.frame(of: text)
            var cursors: [NSCursor] = []
            zone.setCursor = { cursors.append($0) }
            let margin = CGPoint(x: lines.minX - Spacing.l / 2, y: lines.midY)
            let button = CGPoint(x: lines.minX + 30, y: bubble.barY)
            try bubble.move(zone, to: margin)
            try bubble.move(zone, to: margin)
            #expect(cursors == [.iBeam, .iBeam], "the I-beam at each move over the margin")
            try bubble.move(zone, to: button)
            try bubble.move(zone, to: button)
            #expect(cursors.dropFirst(2) == [.arrow], "the arrow once onto a control")
            try bubble.move(zone, to: CGPoint(x: lines.midX, y: lines.midY))
            #expect(cursors.count == 3, "the text sets its own")
            try bubble.move(zone, to: button)
            #expect(cursors.last == .arrow)
            try bubble.move(zone, to: margin)
            zone.mouseExited(with: try bubble.event(.mouseExited, at: margin))
            #expect(cursors.suffix(2) == [.iBeam, .arrow], "the arrow as the pointer leaves the bubble")
        }

        @Test func theTextAndItsMarginShowTheIBeam() {
            #expect(NSTextView().showsTextCursor)
            #expect(CaretZoneView().showsTextCursor)
            #expect(!NSView().showsTextCursor)
        }

        @Test func theTextAndItsMarginTakeTheFirstPressOfAWindowInTheBackground() {
            #expect(InputTextView().acceptsFirstMouse(for: nil))
            #expect(CaretZoneView().acceptsFirstMouse(for: nil))
        }

        /// A bubble of the composer holding a text, or none as a dock, over a bar with a button on
        /// its left, hosted in a window off every screen, never ordered in.
        @MainActor
        final class Bubble {
            let window = PressWindow(
                contentRect: CGRect(x: -20_000, y: -20_000, width: 400, height: 200), styleMask: [.borderless],
                backing: .buffered, defer: false)
            let host = NSHostingView(rootView: AnyView(EmptyView()))

            init(text: String = "", hasText: Bool = true, isDisabled: Bool = false) {
                window.isReleasedWhenClosed = false
                window.contentView = host
                host.rootView = AnyView(
                    GlassComposer {
                        if hasText {
                            ComposerInput("", text: .constant(text), isFocused: .constant(false))
                                .disabled(isDisabled)
                        }
                        HStack {
                            Button("Send") {}.frame(width: 60, height: 30)
                            Spacer()
                        }
                    }
                    .frame(width: 400))
                for _ in 0..<5 {
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: .now.addingTimeInterval(0.01))
                }
            }

            /// The text of the bubble.
            var textView: InputTextView? { find(InputTextView.self) }

            /// The zone behind the bubble.
            var zone: CaretZoneView? { find(CaretZoneView.self) }

            /// The height of the middle of the bar, in the window.
            var barY: CGFloat {
                guard let textView else { return 0 }
                return frame(of: textView).minY - Spacing.s - 15
            }

            /// The frame of a view in the window.
            func frame(of view: NSView) -> CGRect {
                view.convert(view.bounds, to: nil)
            }

            /// The view the window finds under a point of the window.
            func hit(_ point: CGPoint) -> NSView? {
                host.hitTest(host.superview?.convert(point, from: nil) ?? point)
            }

            /// A move of the pointer to a point of the window, as the tracking area of view tells it.
            func move(_ view: NSView, to point: CGPoint) throws {
                view.mouseMoved(with: try event(.mouseMoved, at: point))
            }

            /// An event of the pointer at a point of the window.
            func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
                if type == .mouseExited {
                    return try #require(
                        NSEvent.enterExitEvent(
                            with: type, location: point, modifierFlags: [], timestamp: 0,
                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0,
                            userData: nil))
                }
                return try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            }

            /// Presses at a point of the window, on the view the window finds there, drags through
            /// points, then lifts where the pointer last stood.
            func press(
                at point: CGPoint, clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = [],
                dragTo points: [CGPoint] = []
            ) throws {
                let view = try #require(hit(point))
                func event(_ type: NSEvent.EventType, at location: CGPoint) throws -> NSEvent {
                    try #require(
                        NSEvent.mouseEvent(
                            with: type, location: location, modifierFlags: modifiers,
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 0, clickCount: clickCount, pressure: type == .leftMouseUp ? 0 : 1
                        ))
                }
                window.following = try points.map { try event(.leftMouseDragged, at: $0) }
                window.following.append(try event(.leftMouseUp, at: points.last ?? point))
                view.mouseDown(with: try event(.leftMouseDown, at: point))
                #expect(window.following.isEmpty, "the press was followed to its lift")
            }

            private func find<View: NSView>(_ type: View.Type) -> View? {
                func find(_ view: NSView) -> View? {
                    view as? View ?? view.subviews.lazy.compactMap(find).first
                }
                return find(host)
            }
        }

        /// PressWindow gives a view that follows a press the events the test made for it, from the
        /// window itself, so the test never waits for the queue of the app, which nothing fills: a
        /// view that asks for more is given nothing.
        final class PressWindow: NSWindow {
            /// The events of the press in progress, in their order.
            var following: [NSEvent] = []

            override func nextEvent(matching mask: NSEvent.EventTypeMask) -> NSEvent? {
                guard let index = following.firstIndex(where: { mask.contains(NSEvent.EventTypeMask(type: $0.type)) })
                else { return nil }
                return following.remove(at: index)
            }
        }
    }
#endif
