import AppKit
import DesignSystem
import FeatureCore
import FeatureTesting
import Kit
import XCTest

@testable import Chat

/// The conversation in a window, on a long session, as the settings hide the work of the agent and
/// show it again: the tools leave the rows and come back, and the reader stays on what they read.
/// These run in every build, since they check behavior rather than time.
@MainActor
final class TranscriptToolsToggleTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    func testHidingTheToolsKeepsTheReaderOnWhatTheyReadThenShowsThemBack() throws {
        let settings = SettingsModel(store: KeyValueSettingsStore(store: MemoryKeyValueStore()))
        let harness = ChatHarness(itemCount: 600, settings: settings)
        harness.open()
        harness.settleUntilLaidOut()
        _ = harness.scroll(by: -3_000, frames: 1)
        harness.settle()
        let document = try XCTUnwrap(harness.document)
        let controller = try XCTUnwrap(harness.controller)
        // The reader reads a line of tools, at the top of the view, which the setting takes away:
        // the first row after it that stays comes to the top.
        let rows = Array(harness.model.rows)
        let tools = try XCTUnwrap(rows.indices.dropLast(40).last { rows[$0].isWork })
        let kept = try XCTUnwrap(rows[tools...].first { !$0.isWork }).id
        controller.scroll(to: document.offsets[try XCTUnwrap(document.index(of: rows[tools].id))])
        harness.settle()
        XCTAssertEqual(document.ids[try XCTUnwrap(document.index(at: harness.scrollOffset))], rows[tools].id)

        for shows in [false, true] {
            try settings.update { $0.appearance.showToolsAndEdits = shows }
            harness.settle()
            XCTAssertEqual(harness.model.rows.contains(where: \.isWork), shows, "the work follows the setting")
            let top = try XCTUnwrap(document.index(at: harness.scrollOffset))
            XCTAssertEqual(document.ids[top], kept, "shows \(shows): the reader goes on from where they read")
            XCTAssertEqual(harness.scrollOffset, document.offsets[top], accuracy: 1, "shows \(shows)")
            XCTAssertTrue(harness.rowsInViewAreDrawn, "shows \(shows): the rows in view are drawn")
            harness.assertInvariants("shows the tools: \(shows)")
        }
    }

    func testHidingTheToolsKeepsAReaderAtTheBottomAtTheBottom() throws {
        let settings = SettingsModel(store: KeyValueSettingsStore(store: MemoryKeyValueStore()))
        let harness = ChatHarness(itemCount: 300, settings: settings)
        harness.open()
        harness.settleUntilLaidOut()
        for shows in [false, true] {
            try settings.update { $0.appearance.showToolsAndEdits = shows }
            harness.settle()
            XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1, "shows the tools: \(shows)")
        }
    }
}

extension TranscriptRow {
    /// Whether the row shows the work of the agent, which the settings may hide.
    fileprivate var isWork: Bool {
        switch self {
        case .tools, .file, .agents, .peerMessage: true
        default: false
        }
    }
}
