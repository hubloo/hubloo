import AppKit
import DesignSystem
import FeatureTesting
import Kit
import XCTest

@testable import Chat

/// The selection of the text of the conversation in a window: it follows the reader's drag across
/// rows, and keeps its text while rows are recycled out of view, older rows come above and the
/// agent writes. These run in every build, since they check behavior rather than time.
@MainActor
final class TranscriptSelectionTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    func testSelectsAcrossRowsThenCopiesThemOnceRecycled() throws {
        let harness = ChatHarness(itemCount: 300)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        let (first, last) = try XCTUnwrap(harness.textRowsInView())
        controller.beginSelection(at: try harness.start(of: first), clickCount: 1, extending: false)
        controller.extendSelection(to: try harness.end(of: last))
        XCTAssertTrue(controller.hasSelection)
        let firstText = try harness.texts(of: first).first ?? ""
        let lastText = try harness.texts(of: last).last ?? ""
        // The rows selected leave the view, their canvases taken by other rows.
        _ = harness.scroll(by: -6_000, frames: 4)
        harness.settle(frames: 3)
        XCTAssertNil(harness.document?.canvasesInUse[first])
        var copied = ""
        controller.copyText = { copied = $0.wait() }
        controller.copySelection()
        XCTAssertTrue(copied.hasPrefix(firstText), copied)
        XCTAssertTrue(copied.hasSuffix(lastText), copied)
        // Back in view, the rows draw their selection again.
        let document = try XCTUnwrap(harness.document)
        document.scrollTo(offset: document.offsets[try XCTUnwrap(document.index(of: first))])
        harness.settle(frames: 3)
        XCTAssertFalse(document.canvasesInUse[first]?.selectedRanges.isEmpty ?? true)
    }

    func testKeepsItsTextWhileOlderRowsComeAbove() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        let controller = try XCTUnwrap(harness.controller)
        let document = try XCTUnwrap(harness.document)
        XCTAssertLessThan(document.count, harness.model.rows.count)
        let (first, last) = try XCTUnwrap(harness.textRowsInView())
        controller.beginSelection(at: try harness.start(of: first), clickCount: 1, extending: false)
        controller.extendSelection(to: try harness.end(of: last))
        let selected = controller.selectedText
        XCTAssertFalse(selected.isEmpty)
        harness.settleUntilLaidOut()
        XCTAssertEqual(document.count, harness.model.rows.count)
        XCTAssertEqual(controller.selectedText, selected)
        XCTAssertFalse(document.canvasesInUse[first]?.selectedRanges.isEmpty ?? true)
    }

    func testKeepsItsTextWhileTheAgentWrites() throws {
        let harness = ChatHarness(itemCount: 300, streaming: true)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        let (first, last) = try XCTUnwrap(harness.textRowsInView())
        controller.beginSelection(at: try harness.start(of: first), clickCount: 1, extending: false)
        controller.extendSelection(to: try harness.end(of: last))
        let selected = controller.selectedText
        XCTAssertNotNil(harness.stream(LiveTextScript(tokenCount: 150, codeLines: 20)))
        harness.settle()
        XCTAssertEqual(controller.selectedText, selected)
    }

    func testSelectsEveryRowAndAWordOnADoubleClick() throws {
        let harness = ChatHarness(itemCount: 60)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        controller.selectAllText()
        let all = controller.selectedText
        let (first, _) = try XCTUnwrap(harness.textRowsInView())
        XCTAssertTrue(all.contains(try harness.texts(of: first).first ?? "-"))
        XCTAssertGreaterThan(all.count, 1_000)
        controller.beginSelection(at: try harness.start(of: first), clickCount: 2, extending: false)
        let word = controller.selectedText
        XCTAssertFalse(word.isEmpty)
        XCTAssertFalse(word.contains(" "))
        // A click without a drag lets the selection go.
        controller.beginSelection(at: try harness.start(of: first), clickCount: 1, extending: false)
        controller.endSelection(at: try harness.start(of: first), clickCount: 1, moved: false)
        XCTAssertFalse(controller.hasSelection)
    }

    func testTheComposerTakesTheFocusBackAsTheWindowComesForwardUnlessASelectionKeepsIt() throws {
        let harness = ChatHarness(itemCount: 60)
        harness.open()
        harness.settleUntilLaidOut()
        let window = try XCTUnwrap(harness.window)
        let document = try XCTUnwrap(harness.document)
        let editor = try XCTUnwrap(harness.composerEditor)
        let controller = try XCTUnwrap(harness.controller)
        func comeForward() {
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        }
        controller.selectAllText()
        window.makeFirstResponder(document)
        comeForward()
        XCTAssertTrue(window.firstResponder === document, "the selection keeps the focus, which ⌘C copies")
        XCTAssertTrue(controller.clearSelection())
        comeForward()
        XCTAssertTrue(window.firstResponder === editor, "the composer takes the focus back")
    }

    func testTheComposerLeavesTheFocusWhileTheRewindChoosesAMessage() throws {
        let synthetic = SyntheticSession(id: "ses_rewind", itemCount: 40)
        // The messages of the user the app sent, which the rewind goes back to.
        let items = synthetic.items.filter { $0.agentID.isEmpty }.map { item in
            var item = item
            if case .userMessage = item.content { item.userMessage.clientMessageID = "cm_\(item.id)" }
            return item
        }
        let harness = ChatHarness(session: synthetic.session, items: items)
        harness.open()
        runMainLoop { harness.model.rows.contains { $0.isItem } }
        harness.settleUntilLaidOut()
        let window = try XCTUnwrap(harness.window)
        func comeForward() {
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        }
        harness.model.startRewind()
        XCTAssertNotNil(harness.model.rewind, "the conversation holds messages to rewind to")
        harness.settle(frames: 5)
        window.makeFirstResponder(window.contentView)
        comeForward()
        XCTAssertFalse(window.firstResponder is InputTextView, "the rewind holds the keys")

        harness.model.cancelRewind()
        harness.settle(frames: 5)
        window.makeFirstResponder(window.contentView)
        comeForward()
        let editor = try XCTUnwrap(harness.composerEditor)
        XCTAssertTrue(window.firstResponder === editor, "the composer takes the focus back")
    }

    func testEscapeLetsGoOfTheSelectionBeforeStoppingTheAgent() throws {
        let harness = ChatHarness(itemCount: 60)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        let document = try XCTUnwrap(harness.document)
        var escapes = 0
        document.onEscape = {
            escapes += 1
            return true
        }
        controller.selectAllText()
        document.keyDown(with: try harness.escape())
        XCTAssertFalse(controller.hasSelection)
        XCTAssertEqual(escapes, 0, "the press only let go of the selection")
        document.keyDown(with: try harness.escape())
        XCTAssertEqual(escapes, 1)
    }

    func testEscapeGoesOnPastASelectionWithoutText() throws {
        let harness = ChatHarness(itemCount: 60)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        let document = try XCTUnwrap(harness.document)
        var escapes = 0
        document.onEscape = {
            escapes += 1
            return true
        }
        // A click without a drag leaves a selection that holds no text.
        let (first, _) = try XCTUnwrap(harness.textRowsInView())
        controller.beginSelection(at: try harness.start(of: first), clickCount: 1, extending: false)
        XCTAssertFalse(controller.hasSelection)
        document.keyDown(with: try harness.escape())
        XCTAssertEqual(escapes, 1, "the press went on to stop the agent")
    }

    func testLetsGoOfTheSelectionWithTheConversation() throws {
        let harness = ChatHarness(itemCount: 60)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        controller.selectAllText()
        controller.reset()
        XCTAssertNil(controller.selection)
    }

    func testVoiceOverReadsTheTextSelectedInARow() throws {
        let harness = ChatHarness(itemCount: 60)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        let document = try XCTUnwrap(harness.document)
        let (first, _) = try XCTUnwrap(harness.textRowsInView())
        // A row in view is its canvas; a row out of view an element of the document.
        let canvas = try XCTUnwrap(document.canvasesInUse[first])
        let outOfView = try XCTUnwrap(document.accessibilityChildren()?.compactMap { $0 as? RowElement }.first)
        XCTAssertNil(canvas.accessibilitySelectedText())
        controller.selectAllText()
        let selected = try XCTUnwrap(canvas.accessibilitySelectedText())
        XCTAssertTrue(selected.hasPrefix(try harness.texts(of: first).first ?? "-"))
        XCTAssertLessThan(selected.count, controller.selectedText.count, "the text of that row alone")
        let far = try XCTUnwrap(outOfView.accessibilitySelectedText())
        XCTAssertTrue(controller.selectedText.contains(far))
    }

    // MARK: - Real events

    func testAClickOnALinkOpensIt() throws {
        let (session, items) = ChatHarness.sessionEndingWithALink()
        let harness = ChatHarness(session: session, items: items)
        harness.open()
        runMainLoop { harness.model.rows.contains { $0.isItem } }
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        var opened: [URL] = []
        controller.openLink = { opened.append($0) }
        let point = try XCTUnwrap(harness.linkPoint())
        harness.press(at: point, to: nil)
        XCTAssertEqual(opened.map(\.absoluteString), [ChatHarness.linkAddress])
        XCTAssertFalse(controller.hasSelection)
    }

    func testADragOnTheRowsSelectsTheirText() throws {
        let harness = ChatHarness(itemCount: 300)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        let first = try XCTUnwrap(harness.messageInMiddle())
        let start = try harness.start(of: first)
        harness.press(at: start, to: CGPoint(x: start.x + 40, y: start.y + 120))
        XCTAssertTrue(controller.hasSelection)
        XCTAssertTrue(controller.selectedText.hasPrefix(try harness.texts(of: first).first ?? "-"))
    }

    func testOnlyAPressThatSelectsTextTakesTheFocusFromTheComposer() throws {
        let harness = ChatHarness(itemCount: 300)
        harness.open()
        harness.settleUntilLaidOut()
        let window = try XCTUnwrap(harness.window)
        let document = try XCTUnwrap(harness.document)
        let editor = try XCTUnwrap(harness.composerEditor)
        let controller = try XCTUnwrap(harness.controller)
        XCTAssertFalse(document.acceptsFirstResponder, "the window gives it no focus as a press lands on it")
        window.makeFirstResponder(editor)
        let start = try harness.start(of: try XCTUnwrap(harness.messageInMiddle()))

        harness.press(at: start, to: nil)
        XCTAssertFalse(controller.hasSelection)
        XCTAssertTrue(window.firstResponder === editor, "a click leaves the focus in the composer")

        harness.press(at: start, to: CGPoint(x: start.x + 40, y: start.y + 120))
        XCTAssertTrue(controller.hasSelection)
        XCTAssertTrue(window.firstResponder === document, "the selection takes the focus, which ⌘C copies")

        harness.press(at: start, to: nil)
        XCTAssertFalse(controller.hasSelection)
        XCTAssertFalse(window.firstResponder === document, "a click letting go of the selection gives it up")
    }

    func testASecondaryClickOnASelectionOffersToCopyIt() throws {
        let harness = ChatHarness(itemCount: 60)
        harness.open()
        harness.settleUntilLaidOut()
        let controller = try XCTUnwrap(harness.controller)
        let point = try harness.start(of: try XCTUnwrap(harness.messageInMiddle()))
        XCTAssertNil(try harness.menu(at: point), "nothing to copy yet")
        controller.selectAllText()
        let menu = try XCTUnwrap(try harness.menu(at: point))
        XCTAssertEqual(menu.items.map(\.title), ["Copy"])
    }
}

extension ChatHarness {
    /// The selectable texts of a row.
    func texts(of id: String) throws -> [String] {
        let laid = try XCTUnwrap(controller?.selectionLayout(of: id))
        return SelectionText.blocks(of: laid).map(\.block.text.string)
    }

    /// The first and the last rows in view holding text a reader selects, two different ones.
    func textRowsInView() -> (String, String)? {
        guard let document, let controller, let clip = scrollView?.contentView else { return nil }
        let ids = document.indices(in: clip.bounds).map { document.ids[$0] }.filter { id in
            controller.selectionLayout(of: id).map { !SelectionText.blocks(of: $0).isEmpty } ?? false
        }
        guard let first = ids.first, let last = ids.last, first != last else { return nil }
        return (first, last)
    }

    /// A message of the agent, whose text no action of the row covers, starting within the middle
    /// of the view, away from the bars over its edges.
    func messageInMiddle() -> String? {
        guard let document, let clip = scrollView?.contentView else { return nil }
        let middle = clip.bounds.insetBy(dx: 0, dy: clip.bounds.height / 4)
        return document.indices(in: middle).map { document.ids[$0] }.first { id in
            let isMessage = model.rows.contains { row in
                if case .agentText(id, _, _) = row { true } else { false }
            }
            return isMessage && (try? start(of: id)).map(middle.contains) == true
        }
    }

    /// The point of the document where the first text of a row starts.
    func start(of id: String) throws -> CGPoint {
        let (origin, _) = try place(of: id, last: false)
        return CGPoint(x: origin.x + 1, y: origin.y + 2)
    }

    /// A point of the document below the last text of a row, in the row: its end.
    func end(of id: String) throws -> CGPoint {
        let (origin, size) = try place(of: id, last: true)
        return CGPoint(x: origin.x + size.width, y: origin.y + size.height + 1)
    }

    private func place(of id: String, last: Bool) throws -> (CGPoint, CGSize) {
        let document = try XCTUnwrap(document)
        let laid = try XCTUnwrap(controller?.selectionLayout(of: id))
        let index = try XCTUnwrap(document.index(of: id))
        let blocks = SelectionText.blocks(of: laid)
        let item = try XCTUnwrap(last ? blocks.last : blocks.first)
        let left = max(0, ((document.bounds.width - laid.width) / 2).rounded(.down))
        return (
            CGPoint(x: left + item.origin.x, y: document.offsets[index] + item.origin.y), item.block.size
        )
    }
}
