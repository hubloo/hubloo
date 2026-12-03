import AppKit
import DesignSystem
import FeatureTesting
import Kit
import XCTest

@testable import Chat

/// What the reader folds back in a row whose end stands in the middle of the view, the top of the
/// view within the row: the output of a command shown whole, the lines of a long diff, a long
/// block of code, a long block of tool lines. The footer clicked, at the end of what folds, stays
/// under the pointer.
@MainActor
final class TranscriptFoldBackTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    /// The sessions of the tests of the details.
    private let sessions = TranscriptDetailTests()

    /// Where the end of a row stands in the view, from its top.
    private func end(of id: String, in harness: ChatHarness) throws -> CGFloat {
        let document = try XCTUnwrap(harness.document)
        let index = try XCTUnwrap(document.index(of: id))
        return document.offsets[index + 1] - (try XCTUnwrap(harness.scrollView)).contentView.bounds.minY
    }

    /// Makes the agent answer at length, so that the rows before stand well above the bottom.
    private func answerAtLength(in harness: ChatHarness) {
        let text = (1...12).map { "Une ligne de la réponse \($0), assez longue pour tenir sa place." }
            .joined(separator: "\n\n")
        var last = ""
        for index in 0..<6 {
            last = "itm_foldback_answer_\(index)"
            let id = last
            harness.push {
                $0.id = id
                $0.agentText = .with { $0.text = text }
            }
        }
        harness.waitForItem(last)
        harness.settleUntilInStep()
    }

    /// Scrolls as the reader does until the end of a row, where its footer stands, is in the middle
    /// of the view, the top of the view within the row.
    private func scrollEndToMiddle(of id: String, in harness: ChatHarness) throws {
        answerAtLength(in: harness)
        let clip = try XCTUnwrap(harness.scrollView).contentView.bounds
        _ = harness.scroll(by: try end(of: id, in: harness) - clip.height / 2, frames: 1)
        harness.settleUntilInStep()
        let document = try XCTUnwrap(harness.document)
        let index = try XCTUnwrap(document.index(of: id))
        XCTAssertLessThan(document.offsets[index], harness.scrollOffset, "the top of the view stands within the row")
        XCTAssertFalse(try XCTUnwrap(harness.controller).isPinned, "the reader is up in the conversation")
    }

    /// Folds a row back with its fold commands, the end of the row in the middle of the view, and
    /// checks that its end, where the footer the reader clicked stands, stays where it was.
    private func assertEndStays(of id: String, foldingBack fold: () -> Void, in harness: ChatHarness) throws {
        try scrollEndToMiddle(of: id, in: harness)
        let before = try end(of: id, in: harness)
        let height = try XCTUnwrap(harness.controller?.infos[id]).height
        fold()
        harness.assertInvariants("folded back")
        XCTAssertLessThan(try XCTUnwrap(harness.controller?.infos[id]).height, height, "the row folded back")
        XCTAssertEqual(try end(of: id, in: harness), before, accuracy: 2, "the footer clicked stays under the pointer")
    }

    func testAnOutputFoldedBackInTheMiddleOfTheViewKeepsItsFooterInPlace() throws {
        let harness = sessions.harness(outputLines: 600)
        harness.model.toggleDetail("itm_detail_command")
        harness.model.showWholeOutput("itm_detail_command", true)
        harness.settleUntilInStep()
        let row = try XCTUnwrap(harness.controller?.rows.last(where: sessions.isCommand)?.id)
        try assertEndStays(
            of: row, foldingBack: { harness.model.showWholeOutput("itm_detail_command", false) }, in: harness)
    }

    func testALongDiffFoldedBackInTheMiddleOfTheViewKeepsItsFooterInPlace() throws {
        let harness = sessions.highRowsHarness()
        let controller = try XCTUnwrap(harness.controller)
        controller.perform(.command(ConversationLayouts.toggleFileCommand), on: "itm_detail_file")
        controller.perform(.command(ConversationLayouts.toggleAllLinesCommand), on: "itm_detail_file")
        harness.settleUntilInStep()
        try assertEndStays(
            of: "itm_detail_file",
            foldingBack: {
                controller.perform(.command(ConversationLayouts.toggleAllLinesCommand), on: "itm_detail_file")
            },
            in: harness)
    }

    func testABlockOfCodeFoldedBackInTheMiddleOfTheViewKeepsItsFooterInPlace() throws {
        let harness = sessions.highRowsHarness()
        let controller = try XCTUnwrap(harness.controller)
        let fold = try XCTUnwrap(
            controller.layout(of: "itm_detail_code")?.hits.lazy.compactMap { hit -> String? in
                if case .command(let command) = hit.action, command.contains("/code-fold/") { command } else { nil }
            }.first, "the block of code folds")
        controller.perform(.command(fold), on: "itm_detail_code")
        harness.settleUntilInStep()
        try assertEndStays(
            of: "itm_detail_code", foldingBack: { controller.perform(.command(fold), on: "itm_detail_code") },
            in: harness)
    }

    /// A session ending on a block of sixty searches after a message of the user, the row of the
    /// block named by its first search.
    private func longBlockHarness() -> (harness: ChatHarness, row: String) {
        let synthetic = SyntheticSession(id: "ses_foldback_tools", itemCount: 300)
        var items = synthetic.items
        let start: Int64 = 1_000_000
        items.append(
            .with {
                $0.id = "itm_foldback_ask"
                $0.sessionID = synthetic.session.id
                $0.position = start
                $0.userMessage = .with { $0.text = "Cherche partout." }
            })
        for index in 0..<60 {
            items.append(
                .with {
                    $0.id = "itm_foldback_search_\(index)"
                    $0.sessionID = synthetic.session.id
                    $0.position = start + 1 + Int64(index)
                    $0.toolCall = .with {
                        $0.name = "Grep"
                        $0.toolUseID = "toolu_foldback_search_\(index)"
                        $0.status = .succeeded
                        $0.inputJson = #"{"pattern":"step\#(index)"}"#
                    }
                })
        }
        let harness = ChatHarness(session: synthetic.session, items: items, pageSize: 400)
        harness.open()
        harness.settleUntilInStep()
        return (harness, "itm_foldback_search_0")
    }

    func testALongBlockOfToolsFoldedBackInTheMiddleOfTheViewKeepsItsFooterInPlace() throws {
        let (harness, row) = longBlockHarness()
        let controller = try XCTUnwrap(harness.controller)
        let folded = try XCTUnwrap(controller.infos[row]).height
        controller.perform(.command(ConversationLayouts.toggleToolFoldCommand), on: row)
        harness.settleUntilInStep()
        harness.assertInvariants("the block unfolded")
        XCTAssertGreaterThan(try XCTUnwrap(controller.infos[row]).height, folded * 10, "every line shows")
        try assertEndStays(
            of: row,
            foldingBack: { controller.perform(.command(ConversationLayouts.toggleToolFoldCommand), on: row) },
            in: harness)
        XCTAssertEqual(try XCTUnwrap(controller.infos[row]).height, folded, "the block is as it was folded")
    }
}
