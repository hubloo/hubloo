import DesignSystem
import FeatureCore
import FeatureTesting
import Kit
import XCTest

@testable import Chat

/// The work of the agent hidden and shown again in the largest sessions, of 20,000 and 76,000
/// items: the frame that takes the setting builds the rows again whole and lays out on the spot only
/// what the budget of a frame allows, the rows that come back estimated without reading their calls
/// and left to the background. Each budget is about three times what an Apple silicon Mac measures.
/// Built in release: make perf-swift-budget.
@MainActor
final class ChatToolsScaleTests: XCTestCase {
    /// The work of the main thread for the frame that hides or shows the work of the agent, in
    /// milliseconds: the rows built again whole, compared and placed, as a conversation that opens
    /// places them, about 40 and 60 at 20,000 items, 90 and 125 at 76,000.
    static let toggleChange: [Int: Double] = [20_000: 180, 76_000: 400]

    override func setUpWithError() throws {
        try ChatHarness.skipInDebug()
    }

    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    func testHidingAndShowingTheToolsOfASessionOf20000ItemsStaysInBudget() throws {
        try measure(itemCount: 20_000)
    }

    func testHidingAndShowingTheToolsOfASessionOf76000ItemsStaysInBudget() throws {
        try measure(itemCount: 76_000)
    }

    private func measure(itemCount: Int) throws {
        let settings = SettingsModel(store: KeyValueSettingsStore(store: MemoryKeyValueStore()))
        let harness = ChatHarness(itemCount: itemCount, settings: settings)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(120))
        _ = harness.scroll(by: -20_000, frames: 1)
        harness.settle()
        let size = "\(itemCount / 1000)k"
        for shows in [false, true] {
            // The chat takes the setting as the run loop next turns, in the first frame or the one
            // after: the change is the worst of them.
            let frames = harness.showToolsAndEdits(shows, in: settings, framesAfter: 120)
            let stats = FrameStats(frames)
            let start = ContinuousClock.now
            XCTAssertTrue(harness.settleUntilBackgroundRests())
            let rests = (ContinuousClock.now - start) / .milliseconds(1)
            let rows = harness.model.rows.count
            print("PERF scale \(size) tools shown=\(shows) rows=\(rows) \(stats) background rests in \(rests) ms")
            XCTAssertLessThan(stats.worst, try XCTUnwrap(Self.toggleChange[itemCount]), "shown \(shows)")
        }
        // The share of the frame that builds the rows again whole, apart from the conversation.
        try settings.update { $0.appearance.showToolsAndEdits = false }
        let build = ContinuousClock().measure { _ = harness.model.rows }
        print("PERF scale \(size) tools rows built whole in \(build / .milliseconds(1)) ms")
    }
}
