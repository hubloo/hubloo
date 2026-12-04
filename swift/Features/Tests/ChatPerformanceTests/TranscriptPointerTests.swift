import AppKit
import DesignSystem
import FeatureCore
import FeatureTesting
import XCTest

@testable import Chat

/// The pointer standing still over the conversation while the rows under it move: the row under it
/// says what it would click once a gesture ends, the ease after it stops or the rows rest, never on
/// every frame nor twice for one move, only while the app is active, and never from under the
/// composer or the list it opens over the rows, which the pointer crossing into leaves the arrow, or
/// the I-beam over the text of the composer and the margin of its bubble.
@MainActor
final class TranscriptPointerTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    /// Stands the pointer still over the view, at a share of its height, the app active; returns
    /// the canvas of the row under it, wherever the rows stand.
    private func standPointer(in harness: ChatHarness, at share: CGFloat = 0.5) throws -> () -> RowCanvas? {
        let document = try XCTUnwrap(harness.document)
        let clip = try XCTUnwrap(harness.scrollView?.contentView)
        let inWindow = clip.convert(
            CGPoint(x: clip.bounds.midX, y: clip.bounds.minY + clip.bounds.height * share), to: nil)
        document.pointer.isAppActive = { true }
        document.pointer.location = { _ in inWindow }
        document.pointer.isInside = true
        document.pointer.hovered = nil
        return {
            let point = document.convert(inWindow, from: nil)
            return document.index(at: max(point.y, 0)).flatMap { document.canvas(at: $0) }
        }
    }

    func testTheRowsUnderAStillPointerSayWhatTheyWouldClickOnceTheyRest() throws {
        let harness = ChatHarness(itemCount: 600, streaming: true)
        harness.open()
        harness.settleUntilLaidOut()
        let under = try standPointer(in: harness)
        let document = try XCTUnwrap(harness.document)
        let tokens = harness.tokens()
        // The agent writes, the bottom followed: the rows move under the pointer every frame.
        for _ in 0..<30 {
            tokens(4)
            harness.settle(frames: 1)
        }
        XCTAssertNil(document.pointer.hovered, "the pointer was told on a frame of the stream")
        runMainLoop { document.pointer.hovered != nil }
        XCTAssertNotNil(document.pointer.hovered, "the rows rested")
        XCTAssertTrue(document.pointer.hovered === under())
    }

    func testAGestureThatEndsInAnEaseSaysWhatLiesUnderThePointerOnceTheEaseStops() throws {
        let harness = ChatHarness(itemCount: 2_000)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(60))
        let under = try standPointer(in: harness)
        let document = try XCTUnwrap(harness.document)
        // The gesture and the ease alone: the rows coming to rest wait for the pointer to come in.
        document.pointer.isInside = false
        // A gesture that stops near the bottom, which the view eases to.
        _ = harness.liveScroll(Array(repeating: -3, count: 10))
        XCTAssertNotNil(harness.controller?.ease)
        XCTAssertNil(document.pointer.hovered, "the end of the gesture told the pointer, then the ease again")
        runMainLoop { harness.controller?.ease == nil }
        XCTAssertNotNil(document.pointer.hovered, "the end of the ease told the pointer")
        XCTAssertTrue(document.pointer.hovered === under())
    }

    func testAGestureThatEndsWithoutAnEaseSaysWhatLiesUnderThePointerAtOnce() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settleUntilLaidOut()
        let under = try standPointer(in: harness)
        let document = try XCTUnwrap(harness.document)
        document.pointer.isInside = false
        // Far up from the bottom, within the conversation: nothing to ease to.
        _ = harness.liveScroll(Array(repeating: -40, count: 20))
        XCTAssertNil(harness.controller?.ease)
        XCTAssertNotNil(document.pointer.hovered)
        XCTAssertTrue(document.pointer.hovered === under())
    }

    func testAWheelOrHeldKeysSayWhatLiesUnderThePointerOnceTheScrollRests() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settleUntilLaidOut()
        let document = try XCTUnwrap(harness.document)
        let moves: [(String, () -> Void)] = [
            ("wheel", { _ = harness.scroll(by: -40, frames: 1, legacyWheel: true) }),
            (
                "keys",
                {
                    document.moveUp(nil)
                    harness.settle(frames: 1)
                }
            ),
        ]
        for (name, move) in moves {
            let under = try standPointer(in: harness)
            // A notch or a key repeat a frame: the cursor stays as it is until the rows rest.
            for _ in 0..<30 {
                move()
                XCTAssertNil(document.pointer.hovered, "\(name): the pointer was told on a step of the scroll")
            }
            runMainLoop { document.pointer.hovered != nil }
            XCTAssertNotNil(document.pointer.hovered, "\(name): the rows rested")
            XCTAssertTrue(document.pointer.hovered === under(), name)
        }
    }

    func testAnAppInTheBackgroundLeavesThePointerAlone() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settleUntilLaidOut()
        _ = try standPointer(in: harness)
        let document = try XCTUnwrap(harness.document)
        document.pointer.isAppActive = { false }
        _ = harness.scroll(by: -400, frames: 1, legacyWheel: true)
        harness.settle(frames: 30)
        XCTAssertNil(document.pointer.hovered)
    }

    func testThePointerOverTheComposerLeavesTheRowsAlone() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        controller.configure(readingSize: controller.readingSize, zoom: controller.zoom, bottomInset: 200)
        harness.settle()
        // Within the bottom 200 points of the view, where the composer floats.
        _ = try standPointer(in: harness, at: 0.9)
        let document = try XCTUnwrap(harness.document)
        _ = harness.scroll(by: -400, frames: 1, legacyWheel: true)
        harness.settle(frames: 30)
        XCTAssertNil(document.pointer.hovered)
    }

    func testCrossingIntoTheComposerLeavesTheArrowOnceOrTheIBeamOverItsTextAndMargin() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settleUntilLaidOut()
        let document = try XCTUnwrap(harness.document)
        let window = try XCTUnwrap(harness.window)
        let clip = try XCTUnwrap(harness.scrollView?.contentView)
        let composer = try composerPoints(in: harness)
        let row = clip.convert(CGPoint(x: clip.bounds.midX, y: clip.bounds.midY), to: nil)
        let cursors = recordCursors(of: document)
        func arrows() -> Int { cursors().filter { $0 == .arrow }.count }
        func iBeams() -> Int { cursors().filter { $0 == .iBeam }.count }
        func move(to point: CGPoint) throws {
            let event = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            document.mouseMoved(with: event)
        }
        // Over a row, whose own cursor it sets, then onto a control of the composer, a move at
        // once, and on over it.
        try move(to: row)
        XCTAssertEqual(arrows(), 0)
        try move(to: composer.control)
        XCTAssertEqual(arrows(), 1, "the arrow, once, as the pointer crossed in")
        try move(to: CGPoint(x: composer.control.x - 2, y: composer.control.y))
        XCTAssertEqual(arrows(), 1)
        // From a row straight onto the text of the composer, or the margin of its bubble, which show
        // the I-beam.
        try move(to: row)
        try move(to: composer.text)
        try move(to: row)
        try move(to: composer.margin)
        XCTAssertEqual(arrows(), 1, "no arrow over the I-beam of the text and its margin")
        XCTAssertEqual(iBeams(), 2)
        try move(to: row)
        try move(to: composer.control)
        XCTAssertEqual(arrows(), 2, "and once again as it crossed in again")
    }

    func testTheListOfTheComposerTakesThePointerFromTheRowsUnderIt() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open(readsMarks: true)
        harness.settleUntilLaidOut()
        let document = try XCTUnwrap(harness.document)
        let window = try XCTUnwrap(harness.window)
        document.pointer.isAppActive = { true }
        let arrows = countArrows(of: document)
        // Where the list stands once open: the middle of it, over the rows.
        let point = try openList(in: harness)
        closeList(in: harness)
        rest(document)

        // The pointer stands still over a row there; the list opens over it, then closes.
        document.pointer.location = { _ in point }
        document.pointer.isInside = true
        document.refreshPointer()
        XCTAssertNotNil(document.pointer.hovered, "the pointer stands over a row")
        _ = try openList(in: harness)
        rest(document)
        XCTAssertNil(document.pointer.hovered, "the list covers the pointer")
        XCTAssertEqual(arrows(), 1, "the arrow, once, as the list came over the pointer")
        closeList(in: harness)
        rest(document)
        XCTAssertNotNil(document.pointer.hovered, "the row is under the pointer again")

        // The list open, the pointer moves from a row above it onto it.
        _ = try openList(in: harness)
        rest(document)
        let clip = try XCTUnwrap(harness.scrollView?.contentView)
        let row = clip.convert(CGPoint(x: clip.bounds.midX, y: clip.bounds.minY + clip.bounds.height / 4), to: nil)
        try move(document, in: window, to: row)
        XCTAssertNotNil(document.pointer.hovered, "the pointer moved over a row")
        let before = arrows()
        try move(document, in: window, to: point)
        XCTAssertNil(document.pointer.hovered, "the pointer moved over the list")
        XCTAssertEqual(arrows() - before, 1, "the arrow as the pointer crossed into the list")
    }

    /// Opens the "@" list of the composer, which the files the agent read fill; returns the middle
    /// of the list, in the window.
    private func openList(in harness: ChatHarness) throws -> CGPoint {
        harness.fill("@")
        let shown = runMainLoop {
            harness.drawFrame()
            return (harness.marks[.composerSuggestions]?.height ?? 0) > 0
        }
        XCTAssertTrue(shown, "no list opened")
        // A turn more runs what the conversation queued as the list came: the wait of a still
        // pointer for the rows under it to rest.
        harness.settle(frames: 1)
        let list = try XCTUnwrap(harness.marks[.composerSuggestions])
        let host = try XCTUnwrap(harness.window?.contentView)
        return host.convert(CGPoint(x: list.midX, y: list.midY), to: nil)
    }

    /// Closes the "/" or "@" list of the composer, its text emptied.
    private func closeList(in harness: ChatHarness) {
        harness.fill("")
        XCTAssertTrue(runMainLoop { harness.model.composer.suggestions.isEmpty }, "the list stayed open")
        harness.settle(frames: 1)
    }

    /// Waits for the rows under a still pointer to rest, and the pointer to say what lies under it.
    private func rest(_ document: TranscriptDocument) {
        runMainLoop { document.pointer.restsAt == nil && document.pointer.timer == nil }
    }

    /// Moves the pointer over the conversation to a point of the window, as AppKit tells it.
    private func move(_ document: TranscriptDocument, in window: NSWindow, to point: CGPoint) throws {
        let event = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        document.mouseMoved(with: event)
    }

    func testTheComposerGrowingUnderAStillPointerShowsTheIBeamOverItsTextAndMargin() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settleUntilLaidOut()
        let document = try XCTUnwrap(harness.document)
        document.pointer.isAppActive = { true }
        let cursors = recordCursors(of: document)
        // Where the composer stands once a draft of several lines grows it, then shrinks back.
        let draft = (1...8).map { "Line \($0) of the draft" }.joined(separator: "\n")
        harness.fill(draft)
        let grown = try composerPoints(in: harness)
        harness.fill("")
        // At the bottom, which the conversation follows as the composer grows, then up in the
        // conversation, which stays where it is.
        for place in ["bottom", "up"] {
            if place == "up" { _ = harness.scroll(by: -400, frames: 1) }
            for (name, point) in [("text", grown.text), ("margin", grown.margin)] {
                document.pointer.location = { _ in point }
                document.pointer.isInside = true
                document.refreshPointer()
                XCTAssertNotNil(document.pointer.hovered, "\(place), \(name): the pointer stands over a row")
                let before = cursors().count
                // The draft grows the composer under the still pointer.
                harness.fill(draft)
                runMainLoop { document.pointer.restsAt == nil && document.pointer.timer == nil }
                XCTAssertNil(document.pointer.hovered, "\(place), \(name): the composer covers the pointer")
                XCTAssertEqual(cursors().dropFirst(before), [.iBeam], "\(place), \(name)")
                harness.fill("")
            }
        }
    }
}

/// The helpers of the pointer over the composer.
extension TranscriptPointerTests {
    /// ComposerPoints are points of the window over the composer.
    struct ComposerPoints {
        let control: CGPoint
        let margin: CGPoint
        let text: CGPoint
    }

    /// Points of the window over the composer, as the window finds them: one over a control of the
    /// bar under its text, one over the margin of its bubble, above its text, and one over its text.
    func composerPoints(in harness: ChatHarness) throws -> ComposerPoints {
        let window = try XCTUnwrap(harness.window)
        let editor = try XCTUnwrap(harness.composerEditor)
        let lines = editor.convert(editor.visibleRect, to: nil)
        let hitTest = TranscriptPointer().hitTest
        let text = CGPoint(x: lines.midX, y: lines.midY)
        let margin = CGPoint(x: lines.midX, y: lines.maxY + Spacing.m / 2)
        // The round button ends the bar under the text, on the right.
        let control = try XCTUnwrap(
            stride(from: Spacing.s + 2, to: Spacing.s + Size.control * 2, by: 2).lazy
                .map { CGPoint(x: lines.maxX - Size.control / 2, y: lines.minY - $0) }
                .first { hitTest(window, $0).map { !$0.showsTextCursor } ?? false },
            "no control in the bar")
        XCTAssertTrue(hitTest(window, margin)?.showsTextCursor ?? false, "the window finds the margin there")
        XCTAssertTrue(hitTest(window, text) is NSTextView, "the window finds the text there")
        return ComposerPoints(control: control, margin: margin, text: text)
    }

    /// Counts the arrows the conversation sets.
    func countArrows(of document: TranscriptDocument) -> () -> Int {
        let cursors = recordCursors(of: document)
        return { cursors().filter { $0 == .arrow }.count }
    }

    /// Records the cursors the conversation sets.
    func recordCursors(of document: TranscriptDocument) -> () -> [NSCursor] {
        var cursors: [NSCursor] = []
        document.pointer.setCursor = { cursors.append($0) }
        return { cursors }
    }
}
