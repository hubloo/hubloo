import AppKit
import DesignSystem
import FeatureTesting
import Kit
import SwiftUI
import XCTest

@testable import Chat

/// What the reader opens and closes in the rows of a conversation: the detail of a command and
/// all of its output, a block of code, a file and all its lines, a pasted text, a compaction, the
/// prompt of a sub-agent. Each row stays laid out at the height of what it shows, its views of
/// their own as high as SwiftUI lays them out (ChatHarness.invariantProblems).
@MainActor
final class TranscriptUnfoldTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    /// The command at the end of the conversation, whose output is longer than its detail shows.
    static let commandID = "itm_unfold_command"

    /// A long session whose last items add a compaction, a pasted text, a sub-agent and a command
    /// of long output to the rows it already shows.
    private func open() -> ChatHarness {
        let synthetic = SyntheticSession(id: "ses_unfold", itemCount: 400, endsWithLongAnswer: true)
        var items = synthetic.items
        var position = (items.last?.position ?? 0) + 1
        func add(_ fill: (inout Hubloo_V1_Item) -> Void) {
            var item = Hubloo_V1_Item()
            item.sessionID = synthetic.session.id
            item.position = position
            fill(&item)
            items.append(item)
            position += 1
        }
        add {
            $0.id = "itm_unfold_compaction"
            $0.notice = .with {
                $0.kind = .compacted
                $0.summary = "La conversation a été résumée : les tests, la documentation et la PR."
            }
        }
        add {
            $0.id = "itm_unfold_pasted"
            $0.userMessage = .with {
                $0.text = "Regarde ce journal :\n\n" + (1...40).map { "ligne \($0) du journal" }.joined(separator: "\n")
            }
        }
        add {
            $0.id = "itm_unfold_agent"
            $0.toolCall = .with {
                $0.name = "Agent"
                $0.toolUseID = "toolu_unfold_agent"
                $0.status = .succeeded
                let prompt = (1...12).map { "Étape \($0) : lis le module et note ce qui change." }.joined(
                    separator: " ")
                $0.inputJson = #"{"description":"Relire le module","prompt":"\#(prompt)","name":"scout"}"#
                $0.output = "Fait.\nagentId: scoutx (internal)"
            }
        }
        add {
            $0.id = Self.commandID
            $0.toolCall = .with {
                $0.name = "Bash"
                $0.toolUseID = "toolu_unfold"
                $0.status = .succeeded
                $0.inputJson = #"{"command":"swift test"}"#
                $0.output = (1...40).map { "Test Case \($0) passed." }.joined(separator: "\n")
            }
        }
        let harness = ChatHarness(session: synthetic.session, items: items, pageSize: 500)
        harness.open(size: ChatHarness.wideWindow)
        harness.settleUntilInStep()
        return harness
    }

    func testShowingAllTheOutputOfADetailThenLessFoldsItsRowBack() throws {
        let harness = open()
        let controller = try XCTUnwrap(harness.controller)
        harness.model.toggleDetail(Self.commandID)
        harness.assertInvariants("the detail opened")
        let index = try XCTUnwrap(harness.document?.index(of: controller.rows.last { Self.holdsCommand($0) }?.id ?? ""))
        let folded = try XCTUnwrap(harness.document).heights[index]
        // What "Show all" at the foot of the output does, then "Show less", then "Show all" again.
        harness.model.showWholeOutput(Self.commandID, true)
        harness.assertInvariants("all the output shows")
        let whole = try XCTUnwrap(harness.document).heights[index]
        XCTAssertGreaterThan(whole, folded + 200, "the row grew")
        harness.model.showWholeOutput(Self.commandID, false)
        harness.assertInvariants("the output folded back")
        XCTAssertEqual(try XCTUnwrap(harness.document).heights[index], folded, "the row is as it was folded")
        harness.model.showWholeOutput(Self.commandID, true)
        harness.assertInvariants("all the output shows again")
        XCTAssertEqual(try XCTUnwrap(harness.document).heights[index], whole, "the row is as it was whole")
    }

    /// What the reader shows of an output stays with the chat: a conversation shown again, as
    /// when the chat comes back to the window, shows it as the reader left it.
    func testAnOutputShownWholeStaysSoInAConversationShownAgain() throws {
        let harness = open()
        harness.model.toggleDetail(Self.commandID)
        harness.model.showWholeOutput(Self.commandID, true)
        harness.assertInvariants("all the output shows")
        let whole = try XCTUnwrap(harness.controller?.hostedHeights["detail:\(Self.commandID)"]?.height)

        let again = TranscriptTableController(model: harness.model)
        again.scrollView.frame = CGRect(origin: .zero, size: ChatHarness.wideWindow)
        again.frameDidChange()
        let row = try XCTUnwrap(again.rows.last(where: Self.holdsCommand))
        let state = again.state(for: row, snapshot: again.snapshot())
        XCTAssertEqual(state.openTools[Self.commandID], whole, "the detail shows whole at once")
        again.stop()
    }

    private static func holdsCommand(_ row: TranscriptRow) -> Bool {
        if case .tools(_, let entries) = row { entries.contains { $0.id == commandID } } else { false }
    }

    func testOpeningAndClosingWhatEachRowFoldsKeepsTheRowsInPlace() throws {
        let harness = open()
        let controller = try XCTUnwrap(harness.controller)
        var done: Set<String> = []
        for screen in 0..<8 {
            for (rowID, command) in Self.toggles(in: harness) where done.insert(rowID + command).inserted {
                controller.perform(.command(command), on: rowID)
                harness.assertInvariants("screen \(screen): \(command) once")
                controller.perform(.command(command), on: rowID)
                harness.assertInvariants("screen \(screen): \(command) twice")
            }
            _ = harness.scroll(by: -900, frames: 1)
            harness.settleUntilInStep()
        }
        let kinds = Set(done.compactMap { key in Self.kinds.first { key.contains($0) } })
        XCTAssertEqual(kinds, Set(Self.kinds), "every kind of fold was opened")
    }

    /// The commands that open and close something of a row, as they stand in its layout.
    static let kinds = [
        "tool/toggle/", "/code-fold/", ConversationLayouts.toggleFileCommand,
        ConversationLayouts.toggleAllLinesCommand, ConversationLayouts.expandPastedCommand,
        ConversationLayouts.toggleCompactionCommand, "agent/prompt/",
    ]

    /// What opens or closes in the rows drawn, by the id of the row and the command a click runs.
    private static func toggles(in harness: ChatHarness) -> [(String, String)] {
        guard let document = harness.document else { return [] }
        return document.canvasesInUse.sorted { $0.key < $1.key }.flatMap { id, canvas in
            canvas.rowLayout.hits.compactMap { hit -> (String, String)? in
                guard case .command(let command) = hit.action, kinds.contains(where: command.contains) else {
                    return nil
                }
                return (id, command)
            }
        }
    }
}
