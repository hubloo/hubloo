import AppKit
import DesignSystem
import FeatureTesting
import Kit
import XCTest

@testable import Chat

/// The detail of a command opened in the conversation: a reader at the bottom sees it whole, its
/// end right above the composer, also as the output of a command still running grows in it, unless
/// that would take the top of its row out of view, as a long diff or block of code unfolded high in
/// the view would; a reader up in the conversation stays on the row they read.
@MainActor
final class TranscriptDetailTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    /// The output of a command, of count lines.
    private static func output(lines count: Int) -> String {
        (1...count).map { "Test Case \($0) passed (0.0\($0 % 10) seconds)." }.joined(separator: "\n")
    }

    /// Where the command stands among the items.
    private static let commandPosition: Int64 = 1_000_000

    /// A session ending on a command still running, whose output already holds lines.
    private func harness(outputLines: Int = 12) -> ChatHarness {
        let synthetic = SyntheticSession(id: "ses_detail", itemCount: 300)
        var items = synthetic.items
        items.append(
            .with {
                $0.id = "itm_detail_message"
                $0.sessionID = synthetic.session.id
                $0.position = Self.commandPosition - 1
                $0.userMessage = .with { $0.text = "Lance les tests." }
            })
        items.append(Self.command(session: synthetic.session.id, output: Self.output(lines: outputLines)))
        let harness = ChatHarness(session: synthetic.session, items: items, pageSize: 400)
        harness.open()
        harness.settleUntilInStep()
        return harness
    }

    private static func command(session: String, output: String) -> Hubloo_V1_Item {
        .with {
            $0.id = "itm_detail_command"
            $0.sessionID = session
            $0.position = commandPosition
            $0.toolCall = .with {
                $0.name = "Bash"
                $0.toolUseID = "toolu_detail_command"
                $0.status = .running
                $0.inputJson = #"{"command":"swift test"}"#
                $0.output = output
            }
        }
    }

    /// The bottom of the content of the row of the command, in the document, and the top of the
    /// composer floating over the conversation.
    private func commandBottom(in harness: ChatHarness) throws -> (row: CGFloat, composer: CGFloat) {
        let document = try XCTUnwrap(harness.document)
        let controller = try XCTUnwrap(harness.controller)
        let scrollView = try XCTUnwrap(harness.scrollView)
        let index = try XCTUnwrap(controller.rows.lastIndex(where: isCommand))
        let info = try XCTUnwrap(controller.infos[controller.rows[index].id])
        let clip = scrollView.contentView.bounds
        return (document.offsets[index] + info.height, clip.maxY - scrollView.contentInsets.bottom)
    }

    private func isCommand(_ row: TranscriptRow) -> Bool {
        if case .tools(_, let entries) = row { entries.contains { $0.id == "itm_detail_command" } } else { false }
    }

    private func commandEntry(in harness: ChatHarness) throws -> String {
        let row = try XCTUnwrap(harness.model.rows.last(where: isCommand))
        guard case .tools(_, let entries) = row else { throw XCTSkip("no row of tools") }
        return try XCTUnwrap(entries.first { $0.id == "itm_detail_command" }).id
    }

    /// Whether bottom stands just above the composer: under it by no more than the gaps of the
    /// rows that close the conversation, never behind it.
    private func assertJustAbove(_ bottom: (row: CGFloat, composer: CGFloat), gap: CGFloat, _ message: String) {
        XCTAssertLessThanOrEqual(
            bottom.row, bottom.composer + 0.5, "\(message): the end of the row is behind the composer")
        XCTAssertGreaterThan(bottom.row, bottom.composer - 3 * gap, "\(message): the end of the row stands far above")
    }

    func testADetailOpenedAtTheBottomEndsRightAboveTheComposer() throws {
        let harness = harness()
        let gap = try XCTUnwrap(harness.controller).rowGap
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1, "the reader is at the bottom")
        let closed = try commandBottom(in: harness)
        harness.model.toggleDetail(try commandEntry(in: harness))
        harness.settleUntilInStep()
        let opened = try commandBottom(in: harness)
        XCTAssertGreaterThan(opened.row - closed.row, 3 * Size.followDistance, "the detail is tall")
        assertJustAbove(opened, gap: gap, "opened")
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1, "the reader stays at the bottom")
    }

    func testTheOutputOfACommandGrowingInItsDetailIsFollowedAtTheBottom() throws {
        // The detail shows the last lines of the output: it grows until it holds them.
        let harness = harness(outputLines: 1)
        let gap = try XCTUnwrap(harness.controller).rowGap
        harness.model.toggleDetail(try commandEntry(in: harness))
        harness.settleUntilInStep()
        let before = try commandBottom(in: harness)
        for lines in [3, 6] {
            harness.update { $0 = Self.command(session: harness.sessionID, output: Self.output(lines: lines)) }
            runMainLoop {
                (harness.store.items(for: harness.sessionID, scope: .main) ?? []).contains {
                    $0.toolCall.output.hasSuffix("\(lines) passed (0.0\(lines % 10) seconds).")
                }
            }
            harness.settleUntilInStep()
            assertJustAbove(try commandBottom(in: harness), gap: gap, "\(lines) lines")
        }
        XCTAssertGreaterThan(try commandBottom(in: harness).row, before.row, "the detail grew")
    }

    /// An output shown whole, then folded back while the reader sits at the bottom: the
    /// conversation stays at the bottom, the end of the row right above the composer, nothing under
    /// it.
    func testAnOutputFoldedBackAtTheBottomKeepsTheBottom() throws {
        let harness = harness(outputLines: 40)
        let gap = try XCTUnwrap(harness.controller).rowGap
        harness.model.toggleDetail("itm_detail_command")
        harness.settleUntilInStep()
        harness.model.showWholeOutput("itm_detail_command", true)
        harness.settleUntilInStep()
        // The reader scrolls down to the end of the output.
        _ = harness.scroll(by: harness.distanceToBottom, frames: 1)
        harness.settleUntilInStep()
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1, "the reader is at the bottom")

        harness.model.showWholeOutput("itm_detail_command", false)
        harness.assertInvariants("folded back")
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1, "the conversation stays at the bottom")
        XCTAssertTrue(try XCTUnwrap(harness.controller).isPinned, "the reader follows the bottom still")
        assertJustAbove(try commandBottom(in: harness), gap: gap, "folded back")
    }

    func testADetailOpenedUpInTheConversationKeepsTheReaderOnTheirRow() throws {
        let harness = harness()
        _ = harness.scroll(by: -900, frames: 1)
        harness.settleUntilInStep()
        let document = try XCTUnwrap(harness.document)
        let scrollView = try XCTUnwrap(harness.scrollView)
        let visible = scrollView.contentView.bounds
        let rows = harness.model.rows
        let index = try XCTUnwrap(
            document.indices(in: visible).first { index in
                if case .tools = rows[index], document.offsets[index] > visible.minY { true } else { false }
            }, "a row of tools in view")
        guard case .tools(_, let entries) = rows[index], let entry = entries.first else { return XCTFail("tools") }
        let top = harness.scrollOffset
        let topID = try XCTUnwrap(document.index(at: top).map { document.ids[$0] })
        harness.model.toggleDetail(entry.id)
        harness.settleUntilInStep()
        XCTAssertEqual(harness.scrollOffset, top, accuracy: 0.5, "the view does not move")
        XCTAssertEqual(document.index(at: harness.scrollOffset).map { document.ids[$0] }, topID)
        XCTAssertFalse(try XCTUnwrap(harness.controller).isPinned, "the reader up does not follow the bottom")
    }

    // MARK: - A row high in the view

    /// A session ending on a file edited with a diff of 2,000 lines, then a text holding a block of
    /// 200 lines of code, then short answers: at the bottom, both rows stand high in the view.
    private func highRowsHarness() -> ChatHarness {
        let synthetic = SyntheticSession(id: "ses_detail_high", itemCount: 300)
        var items = synthetic.items
        var position = Self.commandPosition
        func add(_ id: String, _ fill: (inout Hubloo_V1_Item) -> Void) {
            var item = Hubloo_V1_Item()
            item.id = id
            item.sessionID = synthetic.session.id
            item.position = position
            fill(&item)
            items.append(item)
            position += 1
        }
        let diff =
            "--- a/Sources/App.swift\n+++ b/Sources/App.swift\n@@ -1,2000 +1,2000 @@\n"
            + (1...2_000).map { "+    let value\($0) = compute(\($0))" }.joined(separator: "\n")
        add("itm_detail_file") {
            $0.toolCall = .with {
                $0.name = "Edit"
                $0.toolUseID = "toolu_detail_file"
                $0.status = .succeeded
                $0.inputJson = #"{"file_path":"/repo/Sources/App.swift"}"#
                $0.diff = diff
            }
        }
        let code = (1...200).map { "let line\($0) = compute(\($0))" }.joined(separator: "\n")
        add("itm_detail_code") { $0.agentText = .with { $0.text = "Voici le code :\n\n```swift\n\(code)\n```" } }
        for index in 0..<6 {
            add("itm_detail_short_\(index)") { $0.agentText = .with { $0.text = "Étape \(index) faite." } }
        }
        let harness = ChatHarness(session: synthetic.session, items: items, pageSize: 400)
        harness.open()
        // The text shows its plain lines, the whole block of code, until its Markdown lands from
        // away from the main thread, folded: the conversation is in step once it landed.
        harness.settleUntilInStep()
        return harness
    }

    /// The top of a row below the top of the view, and how far the view is from the bottom.
    private func top(of id: String, in harness: ChatHarness) throws -> CGFloat {
        let document = try XCTUnwrap(harness.document)
        let index = try XCTUnwrap(document.index(of: id))
        return document.offsets[index] - (try XCTUnwrap(harness.scrollView)).contentView.bounds.minY
    }

    /// Runs the commands of a row, as clicks on what folds in it, and checks that its top stays
    /// where it was, in view, the reader no longer following the bottom.
    private func assertTopStays(of id: String, through commands: [String], in harness: ChatHarness) throws {
        let controller = try XCTUnwrap(harness.controller)
        let inset = try XCTUnwrap(harness.scrollView).contentInsets.top
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1, "the reader is at the bottom")
        let before = try top(of: id, in: harness)
        XCTAssertGreaterThanOrEqual(before, inset, "the row starts in view")
        for command in commands {
            controller.perform(.command(command), on: id)
            harness.settleUntilInStep()
        }
        let height = try XCTUnwrap(controller.infos[id]).height
        XCTAssertGreaterThan(height, harness.scrollView?.contentView.bounds.height ?? 0, "what opened is tall")
        XCTAssertEqual(try top(of: id, in: harness), before, accuracy: 1, "the top of the row stays where it was")
        XCTAssertFalse(controller.isPinned, "the reader no longer follows the bottom")
    }

    func testALongDiffUnfoldedHighInTheViewAtTheBottomKeepsItsHeaderInView() throws {
        let harness = highRowsHarness()
        try assertTopStays(
            of: "itm_detail_file",
            through: [ConversationLayouts.toggleFileCommand, ConversationLayouts.toggleAllLinesCommand], in: harness)
    }

    func testALongBlockOfCodeUnfoldedAtTheBottomKeepsItsHeaderInView() throws {
        let harness = highRowsHarness()
        let fold = { () -> String? in
            harness.controller?.layout(of: "itm_detail_code")?.hits.lazy.compactMap { hit -> String? in
                if case .command(let command) = hit.action, command.contains("/code-fold/") { command } else { nil }
            }.first
        }
        try assertTopStays(
            of: "itm_detail_code", through: [try XCTUnwrap(fold(), "the block of code folds")], in: harness)
    }
}
