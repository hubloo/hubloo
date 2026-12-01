import Foundation
import Testing

@testable import Kit

/// The edges of the planner: sessions that go away, change their call, or reach the summary.
extension NotificationPlannerTests {
    @Test func notifiesNothingOfASessionDeletedBeforeTheFlush() {
        let waiting = agentSession(.waiting, permission: "Bash")
        var planner = NotificationPlanner()
        _ = planner.receive(change(working, waiting), context: context)
        #expect(planner.hasHeld)

        #expect(planner.receive(change(waiting, nil), context: context) == ["ses_1"])
        #expect(!planner.hasHeld)
        #expect(planner.flush(context).isEmpty)
    }

    @Test func withdrawsTheCallOfASessionArchivedWhileItWaits() {
        let waiting = agentSession(.waiting)
        var archived = waiting
        archived.archived = true
        var planner = NotificationPlanner()
        _ = planner.receive(change(working, waiting), context: context)
        _ = planner.flush(context)

        #expect(planner.receive(change(waiting, archived), context: context) == ["ses_1"])
        #expect(planner.flush(context).isEmpty)
    }

    @Test func notifiesASessionThatEndsAfterItWaited() {
        let waiting = agentSession(.waiting)
        var planner = NotificationPlanner()
        _ = planner.receive(change(working, waiting), context: context)
        #expect(reasons(planner.flush(context)) == [.reply])

        #expect(planner.receive(change(waiting, agentSession(.failed)), context: context) == ["ses_1"])
        #expect(reasons(planner.flush(context)) == [.failed])
    }

    @Test func notifiesNothingAgainForAChangeThatKeepsTheCall() {
        let done = agentSession(.done)
        var planner = NotificationPlanner()
        _ = planner.receive(change(working, done), context: context)
        _ = planner.flush(context)

        #expect(planner.receive(change(done, agentSession(.done, title: "Renamed")), context: context).isEmpty)
        #expect(planner.flush(context).isEmpty)
    }

    @Test func notifiesUpToTheThresholdOneByOne() {
        let sessions = ["ses_1", "ses_2", "ses_3"]
        let notifications = plan(sessions.map { change(agentSession(.working, id: $0), agentSession(.done, id: $0)) })
        #expect(notifications.map(\.sessionID) == sessions)
        #expect(notifications.allSatisfy { !$0.sound })
    }

    @Test func summarizesEndsSilentlyUnlessTheSettingsSaySo() {
        let ids = ["ses_1", "ses_2", "ses_3", "ses_4"]
        let ended = ids.map { change(agentSession(.working, id: $0), agentSession(.done, id: $0)) }
        let silent = plan(ended)
        #expect(silent.count == 1)
        #expect(silent.first?.sound == false)
        #expect(silent.first?.isWaiting == false)
        #expect(plan(ended, context: NotificationContext(soundAtEnd: true)).first?.sound == true)

        var mixed = ended
        mixed[0] = change(agentSession(.working, id: "ses_1"), agentSession(.waiting, id: "ses_1"))
        let summary = plan(mixed)
        #expect(summary.first?.sound == true, "a session that waits plays the sound")
        #expect(summary.first?.isWaiting == false, "not every session told waits")
    }

    @Test func dropsAtTheFlushASessionTheUserOpenedMeanwhile() {
        var planner = NotificationPlanner()
        _ = planner.receive(change(working, agentSession(.waiting)), context: context)
        #expect(planner.flush(NotificationContext(visibleSessionIDs: ["ses_1"])).isEmpty)

        _ = planner.receive(change(agentSession(.waiting), working), context: context)
        _ = planner.receive(change(working, agentSession(.waiting)), context: context)
        #expect(reasons(planner.flush(context)) == [.reply], "a call left unseen is notified once it comes again")
    }
}
