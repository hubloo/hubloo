import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import Tasks

/// What the page of a blocked task says of it.
@Suite struct BlockerTests {
    private func blocked(
        _ id: String, under parent: String = "", reason: String = "",
        agents: [(Hubloo_V1_TaskBlockCause, String)] = []
    ) -> Hubloo_V1_Task {
        var stuck = task(id, under: parent, status: .blocked)
        stuck.blockedReason = reason
        stuck.blockedAgents = agents.map { cause, sessionID in
            .with {
                $0.cause = cause
                $0.sessionID = sessionID
            }
        }
        return stuck
    }

    private func blockers(of id: String, in tasks: [Hubloo_V1_Task]) -> [Blocker] {
        Blocker.blockers(of: id, in: TaskTree(tasks))
    }

    @Test func aTaskThatIsNotBlockedHasNone() {
        #expect(blockers(of: "dev", in: [task("dev", status: .running)]).isEmpty)
        #expect(blockers(of: "gone", in: []).isEmpty)
    }

    @Test func aBlockedTaskSaysWhatWasWrittenOrLeavesItToSay() {
        let said = blockers(of: "dev", in: [blocked("dev", reason: "The key is missing.")])
        #expect(said.map(\.text) == ["The key is missing."])
        #expect(said.first?.answer == nil)
        #expect(blockers(of: "dev", in: [blocked("dev")]).map(\.text) == [""])
    }

    @Test func aTaskBlockedByThoseUnderItSaysTheirs() {
        let tasks = [
            blocked("top"), blocked("dev", under: "top"), blocked("model", under: "dev", reason: "No key."),
            blocked("design", under: "top", reason: "No mockup."), task("tests", under: "top"),
        ]
        let shown = blockers(of: "top", in: tasks)
        #expect(shown.map(\.taskID) == ["model", "design"])
        #expect(shown.map(\.text) == ["No key.", "No mockup."])
        #expect(
            blockers(of: "top", in: [blocked("top", reason: "Later."), blocked("dev", under: "top")]).map(\.text)
                == ["Later.", ""], "its own comes first")
    }

    @Test func anAgentThatAsksIsAnsweredInItsChat() {
        let asks = blockers(of: "dev", in: [blocked("dev", reason: "Which key?", agents: [(.question, "ses_1")])])
        #expect(asks.map(\.text) == ["Which key?"])
        #expect(asks.first?.answer == .reply("ses_1"))
        let waits = blockers(of: "dev", in: [blocked("dev", agents: [(.permission, "ses_1")])])
        #expect(waits.first?.answer == .reply("ses_1"))
        #expect(waits.first?.text.isEmpty == false)
    }

    @Test(arguments: [Hubloo_V1_TaskBlockCause.failure, .silence, .proof])
    func anAgentThatStoppedIsLookedAt(cause: Hubloo_V1_TaskBlockCause) {
        let shown = blockers(of: "dev", in: [blocked("dev", agents: [(cause, "ses_1"), (.failure, "ses_2")])])
        #expect(shown.map(\.answer) == [.open("ses_1"), .open("ses_2")])
        #expect(shown.allSatisfy { !$0.text.isEmpty })
        #expect(Set(shown.map(\.id)).count == 2)
    }

    @Test func aCauseOfALaterServiceSaysWhatIsWritten() {
        let shown = blockers(of: "dev", in: [blocked("dev", reason: "No key.", agents: [(.UNRECOGNIZED(9), "ses_1")])])
        #expect(shown.map(\.text) == ["No key."])
    }
}
