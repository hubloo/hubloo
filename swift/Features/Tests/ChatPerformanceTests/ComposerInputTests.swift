import AppKit
import DesignSystem
import FeatureCore
import FeatureTesting
import XCTest

/// The text of the composer in a window: its focus, its height, its scrolling and its pastes. These
/// run in every build, since they check behavior rather than time.
@MainActor
final class ComposerInputTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    private func openHarness(readsMarks: Bool = false) throws -> (ChatHarness, InputTextView) {
        let harness = ChatHarness(itemCount: 30)
        harness.open(readsMarks: readsMarks)
        harness.settle()
        let editor = try XCTUnwrap(harness.composerEditor as? InputTextView)
        return (harness, editor)
    }

    func testTheComposerTakesTheFocusWhenItShows() throws {
        let (harness, editor) = try openHarness()
        XCTAssertTrue(harness.window?.firstResponder === editor)
    }

    func testTheTextGrowsToTwelveLinesThenScrolls() throws {
        let (harness, editor) = try openHarness()
        let scrollView = try XCTUnwrap(editor.enclosingScrollView)
        let lineHeight = try XCTUnwrap(editor.layoutManager).defaultLineHeight(for: try XCTUnwrap(editor.font))
        XCTAssertEqual(scrollView.frame.height, lineHeight, accuracy: 1, "an empty composer is one line high")

        harness.fill((1...4).map { "ligne \($0)" }.joined(separator: "\n"))
        XCTAssertEqual(scrollView.frame.height, lineHeight * 4, accuracy: 2)

        harness.fill(ChatHarness.longDraft())
        let most = lineHeight * CGFloat(ComposerInputMetrics.maxLines)
        XCTAssertEqual(scrollView.frame.height, most, accuracy: 2)
        XCTAssertGreaterThan(editor.frame.height, most * 10, "the rest of the draft lies under the fold")
    }

    func testTheCaretStaysInSightAsItMoves() throws {
        let (harness, editor) = try openHarness()
        harness.fill(ChatHarness.longDraft())
        XCTAssertTrue(editor.visibleRect.intersects(caretRect(of: editor)), "the caret shows at the middle")

        _ = harness.press(Array(repeating: #selector(NSResponder.moveDown(_:)), count: 40))
        harness.settle(frames: 5)
        XCTAssertTrue(editor.visibleRect.intersects(caretRect(of: editor)), "the text scrolls after the caret")
    }

    func testTheTextScrollsUnderTheTrackpad() throws {
        let (harness, editor) = try openHarness()
        harness.fill(ChatHarness.longDraft())
        let scrollView = try XCTUnwrap(editor.enclosingScrollView)
        let start = scrollView.contentView.bounds.origin.y
        let wheel = try XCTUnwrap(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 100, wheel2: 0, wheel3: 0))
        scrollView.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        harness.settle(frames: 5)
        XCTAssertLessThan(scrollView.contentView.bounds.origin.y, start - 50, "the text went up toward its start")
    }

    func testReturnSendsWhileOptionReturnBreaksTheLine() throws {
        let (harness, editor) = try openHarness()
        _ = harness.type("bonjour")
        _ = harness.press([#selector(NSResponder.insertNewline(_:))])
        harness.settle(frames: 5)
        XCTAssertFalse(editor.string.contains("\n"), "Return sends rather than breaks the line")

        harness.fill("")
        _ = harness.type("un")
        _ = harness.press([#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))])
        _ = harness.type("deux")
        XCTAssertEqual(harness.model.composer.text, "un\ndeux")
    }

    func testALongPasteBecomesAPillAndAShortOneGoesInTheText() throws {
        let (harness, editor) = try openHarness()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.hubloo.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        editor.pasteboard = pasteboard

        pasteboard.clearContents()
        pasteboard.setString("court", forType: .string)
        editor.paste(nil)
        harness.settle(frames: 3)
        XCTAssertEqual(harness.model.composer.text, "court")

        pasteboard.clearContents()
        pasteboard.setString(ChatHarness.longDraft(lineCount: 40), forType: .string)
        editor.paste(nil)
        harness.settle(frames: 3)
        XCTAssertEqual(harness.model.composer.text, "court", "the long paste stays out of the text")
        XCTAssertEqual(harness.model.composer.pastes.map(\.lineCount), [40])
    }

    func testTheListOpensOverTheConversationWithoutMovingIt() throws {
        let (harness, editor) = try openHarness(readsMarks: true)
        // The rows rest first: a render landing later would move the bottom the view follows.
        harness.settleUntilInStep()
        let scrollView = try XCTUnwrap(harness.scrollView)
        let composer = try XCTUnwrap(harness.marks[.chatComposer])
        let inset = scrollView.contentInsets.bottom
        let clip = scrollView.contentView.bounds

        // The files the agent read fill the "@" list, the machine searching none.
        _ = harness.type("@")
        let shown = runMainLoop {
            harness.drawFrame()
            return (harness.marks[.composerSuggestions]?.height ?? 0) > 0
        }
        XCTAssertTrue(shown, "no list opened")
        harness.settle(frames: 5)
        let list = try XCTUnwrap(harness.marks[.composerSuggestions])

        // The composer keeps its room: the conversation under the list stays where it was.
        XCTAssertEqual(harness.marks[.chatComposer], composer)
        XCTAssertEqual(scrollView.contentInsets.bottom, inset)
        XCTAssertEqual(scrollView.contentView.bounds, clip)
        // Right above the composer, in front of the conversation: a press on it reaches the list,
        // one on the text the text.
        XCTAssertEqual(list.maxY, composer.minY - Spacing.s, accuracy: 0.5, "list \(list), composer \(composer)")
        let hit = harness.hitView(at: CGPoint(x: list.midX, y: list.midY))
        XCTAssertEqual(hit?.isDescendant(of: scrollView), false, "hit \(String(describing: hit))")
        let text = editor.convert(editor.bounds, to: nil)
        let host = try XCTUnwrap(harness.window?.contentView)
        let frame = try XCTUnwrap(host.superview)
        let textHit = host.hitTest(frame.convert(CGPoint(x: text.midX, y: text.midY), from: nil))
        XCTAssertEqual(textHit?.isDescendant(of: editor), true, "hit \(String(describing: textHit))")
    }

    private func caretRect(of editor: NSTextView) -> CGRect {
        guard let layoutManager = editor.layoutManager, let container = editor.textContainer else { return .null }
        let location = editor.selectedRange().location
        let glyphs = layoutManager.glyphRange(
            forCharacterRange: NSRange(location: location, length: 0), actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
        rect.size.width = max(rect.width, 1)
        return rect.offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
    }
}
