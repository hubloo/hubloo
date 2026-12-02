import AppKit
import DesignSystem
import FeatureTesting
import XCTest

@testable import Chat

/// The conversation in a window, on a long session: what it holds and where it scrolls. These run
/// in every build, since they check behavior rather than time.
@MainActor
final class TranscriptListTests: XCTestCase {
    /// Less than the height of any row of the conversation.
    static let rowHeight: CGFloat = 16

    override func tearDown() async throws {
        await MainActor.run {
            ChatHarness.closeAll()
            Zoom.apply(.actualSize)
        }
    }

    func testOpensOnTheLastRowsAtTheBottomThenLaysOutTheRowsAbove() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1)
        harness.settleUntilLaidOut()
        let document = try XCTUnwrap(harness.document)
        XCTAssertEqual(document.count, harness.model.rows.count)
        // The rows laid out above leave the reader at the bottom.
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1)
    }

    func testScrollsToTheFirstRowWithoutAJump() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settleUntilLaidOut()
        // The harness scrolls as far as the top of the rows, short of the margin above them.
        let top: CGFloat = 0
        var offset = harness.scrollOffset
        var frames = 0
        while offset > top, frames < 2_000 {
            _ = harness.scroll(by: -400, frames: 1)
            // Each frame moves the view by the distance scrolled, never more: no row above changes
            // height or comes in under the reader.
            XCTAssertEqual(harness.scrollOffset, max(offset - 400, top), accuracy: 0.5)
            offset = harness.scrollOffset
            frames += 1
        }
        XCTAssertEqual(harness.scrollOffset, top, accuracy: 0.5)
        XCTAssertEqual(harness.document?.canvas(at: 0)?.isHidden, false)
    }

    func testKeepsTheViewportFullThroughALongScroll() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settleUntilLaidOut()
        let scrollView = try XCTUnwrap(harness.scrollView)
        let document = try XCTUnwrap(harness.document)
        for _ in 0..<240 {
            _ = harness.scroll(by: -120, frames: 1)
            let visible = scrollView.contentView.bounds
            // The view never stands past either end of the rows, and every row in it is drawn.
            XCTAssertGreaterThanOrEqual(visible.minY, -scrollView.contentInsets.top - 1)
            XCTAssertLessThanOrEqual(visible.maxY, document.frame.maxY + scrollView.contentInsets.bottom + 1)
            let rows = document.indices(in: visible)
            XCTAssertFalse(rows.isEmpty)
            for index in rows {
                let canvas = try XCTUnwrap(document.canvas(at: index), "row \(index) in view has no canvas")
                XCTAssertFalse(canvas.isHidden)
                XCTAssertEqual(canvas.frame, document.frame(of: index))
                let inView = visible.intersection(canvas.frame).offsetBy(dx: -canvas.frame.minX, dy: -canvas.frame.minY)
                XCTAssertTrue(canvas.isDrawn(in: inView), "row \(index) in view is not drawn")
            }
        }
    }

    func testKeepsTheReaderOnTheirRowWhileTheRowsAboveAreLaidOut() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        _ = harness.scroll(by: -300, frames: 1)
        let document = try XCTUnwrap(harness.document)
        let top = harness.scrollOffset
        let index = try XCTUnwrap(document.index(at: max(top, 0)))
        let id = document.ids[index]
        let into = top - document.offsets[index]
        harness.settleUntilLaidOut()
        // Hundreds of rows came above: the reader still sees the same row at the same place.
        let moved = try XCTUnwrap(document.ids.firstIndex(of: id))
        XCTAssertGreaterThan(moved, index)
        XCTAssertEqual(harness.scrollOffset - document.offsets[moved], into, accuracy: 0.5)
    }

    func testDrawsNoRowItLetsGoOfAsTheRowsAboveAreLaidOut() throws {
        // At the bottom, then up in the conversation: each page laid out above moves the rows the
        // reader sees, which are tiled where the view ends up, not where it was.
        for distance: CGFloat in [0, -300] {
            let harness = ChatHarness(itemCount: 600)
            harness.open()
            if distance != 0 { _ = harness.scroll(by: distance, frames: 1) }
            let document = try XCTUnwrap(harness.document)
            let configure = document.configure
            var configured: Set<String> = []
            document.configure = { canvas, index in
                configured.insert(document.ids[index])
                configure?(canvas, index)
            }
            let before = Set(document.canvasesInUse.keys)
            harness.settleUntilLaidOut()
            XCTAssertGreaterThan(document.count, before.count, "rows came above")
            let drawnAndLetGo = configured.subtracting(document.canvasesInUse.keys)
            XCTAssertEqual(drawnAndLetGo, [], "\(distance): rows drawn, then let go")
            harness.close()
        }
    }

    func testKeepsTheRowsInViewWhileRowsAreAppendedBelowAReaderWhoScrolledUp() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settleUntilLaidOut()
        _ = harness.scroll(by: -600, frames: 2)
        harness.settle()
        let offset = harness.scrollOffset
        let distance = harness.distanceToBottom
        harness.append(3)
        // The reader did not move, and the rows came below them.
        XCTAssertEqual(harness.scrollOffset, offset, accuracy: 0.5)
        XCTAssertGreaterThan(harness.distanceToBottom, distance + Self.rowHeight)
    }

    func testFollowsTheTextStreamedWhileAtTheBottom() throws {
        let harness = ChatHarness(itemCount: 300, streaming: true)
        harness.open()
        harness.settle()
        let document = try XCTUnwrap(harness.scrollView?.documentView)
        let height = document.frame.height
        XCTAssertNotNil(harness.stream(LiveTextScript(tokenCount: 150, codeLines: 20)))
        harness.settle()
        XCTAssertGreaterThan(document.frame.height, height)
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1)
    }

    func testLeavesAReaderWhoScrolledUpWhereTheyAreWhileTextStreams() throws {
        let harness = ChatHarness(itemCount: 300, streaming: true)
        harness.open()
        harness.settleUntilLaidOut()
        _ = harness.scroll(by: -800, frames: 1)
        let offset = harness.scrollOffset
        XCTAssertNotNil(harness.stream(LiveTextScript(tokenCount: 150, codeLines: 20)))
        harness.settle()
        XCTAssertEqual(harness.scrollOffset, offset, accuracy: 0.5)
    }

    func testThePageKeysScrollAScreenAndTheEndKeysReachTheEnds() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settleUntilLaidOut()
        let document = try XCTUnwrap(harness.document)
        let scrollView = try XCTUnwrap(harness.scrollView)
        let bottom = harness.scrollOffset
        document.pageUp(nil)
        XCTAssertLessThan(harness.scrollOffset, bottom - scrollView.contentView.bounds.height / 2)
        document.scrollToBeginningOfDocument(nil)
        XCTAssertEqual(harness.scrollOffset, -scrollView.contentInsets.top, accuracy: 0.5)
        document.scrollToEndOfDocument(nil)
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1)
    }

    func testOffersEveryRowToVoiceOver() throws {
        let harness = ChatHarness(itemCount: 200)
        harness.open()
        harness.settleUntilLaidOut()
        let document = try XCTUnwrap(harness.document)
        let children = try XCTUnwrap(document.accessibilityChildren())
        XCTAssertEqual(children.count, harness.model.rows.count)
        // A row out of view reads the text it would draw.
        let first = try XCTUnwrap(children.first as? NSAccessibilityElement)
        XCTAssertFalse((first.accessibilityLabel() ?? "").isEmpty)
    }

    func testAZoomKeepsTheReaderOnTheRowTheyReadAndLaysOutEveryRowAgain() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settleUntilLaidOut()
        _ = harness.scroll(by: -3_000, frames: 1)
        harness.settle()
        let document = try XCTUnwrap(harness.document)
        let controller = try XCTUnwrap(harness.controller)
        let scrollView = try XCTUnwrap(harness.scrollView)
        // The reader reads a row partway: the zoom keeps that row at the top, at the same share.
        let top = harness.scrollOffset
        let index = try XCTUnwrap(document.index(at: top))
        let id = document.ids[index]
        let share = { (top: CGFloat) -> CGFloat in
            let row = document.ids.firstIndex(of: id) ?? 0
            return (top - document.offsets[row]) / (controller.infos[id]?.height ?? 1)
        }
        let read = share(top)
        for zoom in [Zoom(percent: 150), Zoom(percent: 85), .actualSize] {
            _ = harness.zoom(to: zoom)
            XCTAssertEqual(controller.zoom, zoom, "\(zoom.percent): the conversation takes the zoom of the app")
            let atTop = try XCTUnwrap(document.index(at: harness.scrollOffset))
            XCTAssertEqual(document.ids[atTop], id, "\(zoom.percent): the reader is on their row at once")
            XCTAssertEqual(share(harness.scrollOffset), read, accuracy: 0.05, "\(zoom.percent)")
            XCTAssertTrue(harness.rowsInViewAreDrawn, "\(zoom.percent): the rows in view are drawn")
            for index in document.indices(in: scrollView.contentView.bounds) {
                XCTAssertEqual(controller.infos[document.ids[index]]?.zoom, zoom, "\(zoom.percent): row \(index)")
            }
            XCTAssertTrue(harness.settleUntilBackgroundRests())
            XCTAssertTrue(controller.infos.values.allSatisfy { $0.zoom == zoom }, "\(zoom.percent): every row")
            XCTAssertEqual(document.ids[try XCTUnwrap(document.index(at: harness.scrollOffset))], id)
            XCTAssertEqual(share(harness.scrollOffset), read, accuracy: 0.05, "\(zoom.percent): once laid out")
            XCTAssertEqual(scrollView.contentInsets.top, Zoom.with(zoom) { Spacing.xl })
            XCTAssertEqual(
                controller.width,
                Zoom.with(zoom) { TranscriptTableController.contentWidth(for: scrollView.contentSize.width) })
        }
    }

    func testAZoomKeepsAReaderAtTheBottomAtTheBottom() throws {
        let harness = ChatHarness(itemCount: 300)
        harness.open()
        harness.settleUntilLaidOut()
        let height = try XCTUnwrap(harness.document).frame.height
        _ = harness.zoom(to: Zoom(percent: 135))
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1)
        XCTAssertTrue(harness.settleUntilBackgroundRests())
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1)
        XCTAssertGreaterThan(try XCTUnwrap(harness.document).frame.height, height * 1.2)
    }

    func testShowsNoRowInViewCutAsTheWindowResizesAtALargeZoom() throws {
        // At 150 %, a row laid out again at a narrower width grows past the image it shows until
        // its new one comes: the band draws on the spot rather than show the row cut for a frame.
        let harness = ChatHarness(itemCount: 600, endsWithLongAnswer: true)
        harness.open(size: CGSize(width: 1_600, height: 1_000))
        harness.settleUntilLaidOut()
        _ = harness.zoom(to: Zoom(percent: 150))
        XCTAssertTrue(harness.settleUntilBackgroundRests())
        _ = harness.scroll(by: -2_000, frames: 1)
        harness.settle()
        var cut = 0
        _ = harness.resize(frames: 120) { cut += harness.rowsInViewAreDrawn ? 0 : 1 }
        XCTAssertEqual(cut, 0, "frames showing a row in view cut")
    }

    func testAZoomDuringAResizeLaysOutEveryRowAtTheLastWidthAndZoom() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settleUntilLaidOut()
        _ = harness.scroll(by: -3_000, frames: 1)
        harness.settle()
        let document = try XCTUnwrap(harness.document)
        let controller = try XCTUnwrap(harness.controller)
        let scrollView = try XCTUnwrap(harness.scrollView)
        let id = document.ids[try XCTUnwrap(document.index(at: harness.scrollOffset))]
        let zoom = Zoom(percent: 120)
        _ = harness.resize(step: 40, span: 200, frames: 3)
        _ = harness.zoom(to: zoom)
        // Halfway through the resize, the rows in view take the zoom at once, at the width of the
        // frame; a batch laid out at the zoom before lands nowhere.
        for index in document.indices(in: scrollView.contentView.bounds) {
            let info = try XCTUnwrap(controller.infos[document.ids[index]])
            XCTAssertEqual(info.zoom, zoom, "row \(index)")
            XCTAssertEqual(info.width, controller.width, "row \(index)")
        }
        _ = harness.resize(step: 40, span: 200, frames: 3)
        harness.settle(frames: 2)
        XCTAssertTrue(
            document.indices(in: scrollView.contentView.bounds).allSatisfy {
                controller.infos[document.ids[$0]]?.zoom == zoom
            }, "a resize leaves the rows in view at the zoom")
        XCTAssertTrue(harness.settleUntilBackgroundRests())
        XCTAssertTrue(controller.infos.values.allSatisfy { $0.zoom == zoom && $0.width == controller.width })
        XCTAssertTrue(controller.staleIDs.isEmpty)
        XCTAssertTrue(harness.rowsInViewAreDrawn)
        let row = try XCTUnwrap(document.ids.firstIndex(of: id))
        XCTAssertTrue(document.frame(of: row).insetBy(dx: 0, dy: -1).contains(CGPoint(x: 1, y: harness.scrollOffset)))
    }

    func testKeepsTheReaderOnTheirRowAsTheWindowNarrows() throws {
        let harness = ChatHarness(itemCount: 300)
        harness.open()
        harness.settleUntilLaidOut()
        _ = harness.scroll(by: -1_500, frames: 1)
        let document = try XCTUnwrap(harness.document)
        let index = try XCTUnwrap(document.index(at: harness.scrollOffset))
        let id = document.ids[index]
        _ = harness.resize(step: 40, span: 200, frames: 4)
        harness.settleUntilLaidOut()
        let row = try XCTUnwrap(document.ids.firstIndex(of: id))
        XCTAssertTrue(document.frame(of: row).insetBy(dx: 0, dy: -1).contains(CGPoint(x: 1, y: harness.scrollOffset)))
    }
}

extension ChatHarness {
    /// How far the bottom of the conversation is below the bottom of the view.
    var distanceToBottom: CGFloat {
        guard let scrollView, let document = scrollView.documentView else { return 0 }
        return document.frame.height + scrollView.contentInsets.bottom - scrollView.contentView.bounds.maxY
    }

    /// The view holding the rows of the conversation.
    var document: TranscriptDocument? {
        scrollView?.documentView as? TranscriptDocument
    }

    /// The controller keeping the conversation in step with its model.
    var controller: TranscriptTableController? {
        document?.controller
    }

    /// Whether every row in view holds its drawing, in bands of its own, over the part in view: a
    /// measure of frames that drew nothing would say nothing.
    var rowsInViewAreDrawn: Bool {
        guard let document, let visible = scrollView?.contentView.bounds else { return false }
        let indices = document.indices(in: visible)
        return !indices.isEmpty
            && indices.allSatisfy { index in
                guard let canvas = document.canvas(at: index), canvas.bandCount > 0 || canvas.rowLayout.items.isEmpty
                else { return false }
                let inView = visible.intersection(canvas.frame).offsetBy(dx: -canvas.frame.minX, dy: -canvas.frame.minY)
                return canvas.rowLayout.items.isEmpty || canvas.isDrawn(in: inView)
            }
    }

    /// Runs the main actor until the background of the conversation rests: it laid out every row
    /// it was given, the hidden and stale ones too, handed them over and stopped. It waits on the
    /// task of the background ending, a batch at a time however long a busy machine takes, never on
    /// a number of frames; the hang guard alone is a time. Returns whether it rested.
    @discardableResult
    func settleUntilBackgroundRests(hangGuard: Duration = .seconds(120)) -> Bool {
        guard let controller else { return false }
        let ended = BackgroundEnd()
        let deadline = ContinuousClock.now + hangGuard
        while let worker = controller.worker, ContinuousClock.now < deadline {
            ended.isDone = false
            Task { @MainActor in
                await worker.value
                ended.isDone = true
            }
            while !ended.isDone, ContinuousClock.now < deadline {
                RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
            }
        }
        settle(frames: 2)
        return controller.worker == nil
    }

    /// Draws frames until every row of the conversation is laid out and placed, or timeout passes.
    func settleUntilLaidOut(timeout: Duration = hangGuard) {
        let deadline = ContinuousClock.now + timeout
        while (document?.count ?? 0) < model.rows.count, ContinuousClock.now < deadline {
            settle(frames: 2)
        }
        settle(frames: 2)
    }
}

/// BackgroundEnd says the task of the background a harness waits on ended.
@MainActor
final class BackgroundEnd {
    var isDone = false
}
