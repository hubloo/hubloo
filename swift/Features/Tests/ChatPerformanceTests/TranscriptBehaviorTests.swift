import AppKit
import DesignSystem
import FeatureTesting
import Kit
import SwiftUI
import XCTest

@testable import Chat

/// What the conversation does beyond scrolling: the rows it draws again after a new width or
/// reading size, the work it leaves to the background, the layouts it keeps, what VoiceOver reads,
/// a long text rendered away, and the older pages it brings. These run in every build, since they
/// check behavior rather than time.
@MainActor
final class TranscriptBehaviorTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    /// Checks that every canvas in use draws the layout the controller holds for its row.
    private func assertCanvasesDrawTheirLayouts(
        _ harness: ChatHarness, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let controller = try XCTUnwrap(harness.controller)
        let document = try XCTUnwrap(harness.document)
        let visible = try XCTUnwrap(harness.scrollView?.contentView.bounds)
        for index in document.indices(in: visible) {
            let id = document.ids[index]
            let canvas = try XCTUnwrap(document.canvas(at: index), file: file, line: line)
            let info = try XCTUnwrap(controller.infos[id], file: file, line: line)
            XCTAssertEqual(
                canvas.layoutVersion, info.version, "row \(index) draws an old layout", file: file, line: line)
            XCTAssertEqual(canvas.rowLayout.width, controller.width, file: file, line: line)
            XCTAssertEqual(info.readingSize, controller.readingSize, file: file, line: line)
        }
    }

    func testTheRowsShownAreThoseOfTheModelAfterItemsComeOneByOne() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        for index in 0..<12 {
            harness.append(text: "Réponse \(index)")
            harness.settle(frames: 2)
        }
        harness.settle()
        let rows = harness.model.rows
        XCTAssertEqual(controller.rows.map(\.id), rows.map(\.id))
        // Every row the conversation knows stands as the model built it, those it did not compare
        // again included.
        let stale = rows.filter { row in controller.infos[row.id].map { $0.row != row } ?? false }
        XCTAssertEqual(stale.map(\.id), [])
    }

    func testRowsInViewDrawTheirNewLayoutAfterAResize() throws {
        let harness = ChatHarness(itemCount: 300)
        harness.open(size: CGSize(width: 700, height: 900))
        harness.settleUntilLaidOut()
        _ = harness.resize(step: 40, span: 200, frames: 3)
        harness.settle()
        try assertCanvasesDrawTheirLayouts(harness)
    }

    func testRowsInViewDrawTheirNewLayoutAfterAReadingSizeChange() throws {
        let harness = ChatHarness(itemCount: 300)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        controller.configure(readingSize: .large, zoom: controller.zoom, bottomInset: controller.bottomInset)
        harness.settle()
        try assertCanvasesDrawTheirLayouts(harness)
    }

    func testANewWidthLeavesTheRowsOutOfViewToTheBackground() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open(size: CGSize(width: 700, height: 900))
        XCTAssertTrue(harness.settleUntilBackgroundRests(), "the background lays out the conversation")
        let controller = try XCTUnwrap(harness.controller)
        let before = controller.mainLayoutCount
        _ = harness.resize(step: 40, span: 200, frames: 1)
        let inView = harness.document?.indices(in: harness.scrollView?.contentView.bounds ?? .zero).count ?? 0
        // The main thread lays out the rows in view, never the hundreds above them.
        XCTAssertLessThanOrEqual(controller.mainLayoutCount - before, inView + 2)
        harness.append(1)
        XCTAssertLessThanOrEqual(controller.mainLayoutCount - before, inView + 6)
        // The background lays out the rows out of view at the new width, however long it takes.
        XCTAssertTrue(harness.settleUntilBackgroundRests(), "the background lays out the rows out of view")
        XCTAssertTrue(controller.staleIDs.isEmpty)
        XCTAssertTrue(controller.infos.values.allSatisfy { $0.width == controller.width })
    }

    func testStoppingLetsTheBackgroundGo() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        let controller = try XCTUnwrap(harness.controller)
        let shown = harness.document?.count
        controller.stop()
        XCTAssertNil(controller.worker)
        harness.settle(frames: 30)
        XCTAssertEqual(harness.document?.count, shown)
    }

    func testKeepsTheLayoutsOfTheRowsNearTheViewAlone() throws {
        let harness = ChatHarness(itemCount: 2_000)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        XCTAssertGreaterThan(controller.infos.count, LayoutCache.capacity)
        XCTAssertLessThanOrEqual(controller.cache.count, LayoutCache.capacity)
        _ = harness.scroll(by: -400, frames: 60)
        harness.settle()
        XCTAssertLessThanOrEqual(controller.cache.count, LayoutCache.capacity)
        try assertCanvasesDrawTheirLayouts(harness)
    }

    func testForgetsTheRowsOfAnotherChat() throws {
        let harness = ChatHarness(itemCount: 300)
        harness.open()
        harness.settleUntilLaidOut()
        let agent = try XCTUnwrap(
            harness.model.rows.lazy.compactMap { row -> String? in
                if case .agents(_, let entries) = row { entries.first?.id } else { nil }
            }.first)
        harness.model.openAgent(agent)
        harness.settle()
        let controller = try XCTUnwrap(harness.controller)
        let shown = Set(harness.model.rows.map(\.id))
        XCTAssertTrue(Set(controller.infos.keys).isSubset(of: shown))
    }

    func testMeasuresAViewOfItsOwnAgainWhenItsContentChanges() throws {
        let harness = ChatHarness(itemCount: 30)
        harness.open()
        let controller = try XCTUnwrap(harness.controller)
        var made = 0
        let view = {
            made += 1
            return AnyView(Text("Une ligne").padding())
        }
        _ = controller.hostedHeight(key: "detail:x", content: 1, view: view)
        _ = controller.hostedHeight(key: "detail:x", content: 1, view: view)
        XCTAssertEqual(made, 1, "the same content is measured once")
        _ = controller.hostedHeight(key: "detail:x", content: 2, view: view)
        XCTAssertEqual(made, 2, "another content is measured again")
        XCTAssertEqual(controller.hostedHeights["detail:x"]?.content, 2)
    }

    func testOffersEveryRowToVoiceOverOnceAndScrollsToIt() throws {
        let harness = ChatHarness(itemCount: 300)
        harness.open()
        harness.settleUntilLaidOut()
        let document = try XCTUnwrap(harness.document)
        let first = try XCTUnwrap(document.accessibilityChildren()?.first as? RowElement)
        // The element of a row out of view is made once and kept.
        XCTAssertTrue(document.accessibilityChildren()?.first as AnyObject === first)
        XCTAssertFalse((first.accessibilityLabel() ?? "").isEmpty)
        first.accessibilityPerformAction(RowElement.scrollToVisible)
        harness.settle(frames: 3)
        XCTAssertEqual(harness.scrollOffset, max(document.offsets[0], 0), accuracy: 1)
    }

    func testShowsALongTextPlainUntilItsRenderLands() throws {
        let harness = ChatHarness(itemCount: 30)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        let cache = harness.model.renderCache
        var plain: [String: Int] = [:]
        var rendered: [String] = []
        let relayout = cache.didRender
        cache.didRender = { id in
            plain[id] = controller.layout(of: id)?.texts.count
            rendered.append(id)
            relayout?(id)
        }
        // One block past the limit the cache renders inline: a list of three hundred items.
        let list = (0..<300).map { "- point \($0) de la liste" }
        harness.append(text: list.joined(separator: "\n"))
        harness.spin(timeout: 5) { !rendered.isEmpty }
        let id = try XCTUnwrap(rendered.first)
        // The row showed its plain text, one text, until the render landed away from the main
        // thread; then it lays out again, a text per item.
        XCTAssertEqual(plain[id], 1)
        XCTAssertGreaterThan(controller.layout(of: id)?.texts.count ?? 0, 300)
    }

    /// A session whose latest items are those of a sub-agent, as the history imports them: the
    /// main conversation stands before them.
    private func importedShape(subagentItems: Int) -> (Hubloo_V1_Session, [Hubloo_V1_Item]) {
        let synthetic = SyntheticSession(id: "ses_imported", itemCount: 200)
        var items = synthetic.items.filter { $0.agentID.isEmpty }
        for index in 0..<subagentItems {
            var item = Hubloo_V1_Item()
            item.id = "itm_sub_\(index)"
            item.sessionID = "ses_imported"
            item.agentID = "toolu_background"
            item.position = Int64(items.count + 1)
            item.agentText = .with { $0.text = "Étape \(index)" }
            items.append(item)
        }
        var session = synthetic.session
        session.imported = true
        return (session, items)
    }

    func testBringsTheOlderPagesUntilTheConversationShows() throws {
        let (session, items) = importedShape(subagentItems: 350)
        let harness = ChatHarness(session: session, items: items, knowsScopes: false)
        harness.open()
        harness.spin(timeout: 5) { (harness.document?.count ?? 0) > 10 }
        // No scroll of the reader: the pages of the sub-agent come one after the other, then the
        // conversation before them.
        XCTAssertGreaterThan(harness.document?.count ?? 0, 10)
        XCTAssertGreaterThan(harness.document?.frame.height ?? 0, harness.scrollView?.contentView.bounds.height ?? 0)
    }

    func testBringsTheMessagesPastManyPagesOfSubAgents() throws {
        // More pages of a sub-agent than the conversation brings once rows show.
        let (session, items) = importedShape(subagentItems: 900)
        let harness = ChatHarness(session: session, items: items, knowsScopes: false)
        harness.open()
        harness.spin(timeout: 10) { harness.model.rows.contains { $0.isItem } && (harness.document?.count ?? 0) > 10 }
        XCTAssertTrue(harness.model.rows.contains { $0.isItem })
        XCTAssertGreaterThan(harness.document?.count ?? 0, 10)
    }

    func testBringsAPageAtOnceUnderAConversationShorterThanTheView() throws {
        // Pages of four items: the first holds a row or two, far shorter than the view.
        let synthetic = SyntheticSession(id: "ses_short", itemCount: 400)
        let harness = ChatHarness(session: synthetic.session, items: synthetic.items, pageSize: 4)
        let view = { harness.scrollView?.contentView.bounds.height ?? 0 }
        harness.open()
        harness.spin(timeout: 10) { (harness.document?.frame.height ?? 0) > view() }
        // No scroll of the reader: the pages came until the rows fill the view.
        XCTAssertGreaterThan(harness.store.items(for: synthetic.session.id, scope: .main)?.count ?? 0, 4)
        XCTAssertGreaterThan(harness.document?.frame.height ?? 0, view())
    }

    func testBringsAFewPagesAtMostWithoutAMoveOfTheReaderOnceRowsShow() throws {
        let synthetic = SyntheticSession(id: "ses_long", itemCount: 3_000)
        let harness = ChatHarness(session: synthetic.session, items: synthetic.items)
        harness.open()
        harness.settle(frames: 120)
        let pages = TranscriptTableController.olderPagesAlone + 1
        XCTAssertLessThanOrEqual(harness.store.items(for: synthetic.session.id, scope: .main)?.count ?? 0, pages * 100)
    }

    func testBringsPagesOfSubAgentsUpToABoundWithoutAMoveOfTheReader() throws {
        // More pages of a sub-agent than the bound, from a service that pages every agent.
        let bound = TranscriptTableController.olderPagesWithoutRows
        let (session, items) = importedShape(subagentItems: (bound + 20) * 20)
        let harness = ChatHarness(session: session, items: items, pageSize: 20, knowsScopes: false)
        harness.open()
        harness.spin(timeout: 20) { (harness.controller?.olderPagesUnasked ?? 0) >= bound }
        harness.settle(frames: 120)
        XCTAssertEqual(harness.controller?.olderPagesUnasked, bound)
        XCTAssertTrue(harness.model.hasOlderItems, "the pages stop before the conversation")
        XCTAssertFalse(harness.model.rows.contains { $0.isItem })
    }

    func testOpensTheConversationWithoutAPageOfItsSubAgents() throws {
        let (session, items) = importedShape(subagentItems: 12_000)
        let harness = ChatHarness(session: session, items: items)
        harness.open()
        harness.spin(timeout: 5) { (harness.document?.count ?? 0) > 10 }
        XCTAssertGreaterThan(harness.document?.count ?? 0, 10)
        let held = harness.store.items(for: session.id, scope: .main) ?? []
        XCTAssertTrue(held.allSatisfy { $0.agentID.isEmpty })
        XCTAssertNil(harness.store.items(for: session.id), "the items of every agent are never read")
    }
}
