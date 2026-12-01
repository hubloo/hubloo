import Foundation
import Testing

@testable import Kit

func agentSession(
    _ state: Hubloo_V1_SessionState, id: String = "ses_1", title: String = "Fix the login",
    permission tool: String? = nil, request: String = "req_1"
) -> Hubloo_V1_Session {
    .with {
        $0.id = id
        $0.state = state
        $0.title = title
        $0.cwd = "/Users/me/code/api"
        if let tool {
            $0.pendingPermissions = [
                .with {
                    $0.requestID = request
                    $0.toolName = tool
                    $0.inputJson = #"{"command":"echo $SECRET_TOKEN"}"#
                }
            ]
        }
    }
}

func change(
    _ previous: Hubloo_V1_Session?, _ current: Hubloo_V1_Session?, live: Bool = true, machine: String = "m1"
) -> SessionChange {
    SessionChange(machineID: machine, previous: previous, current: current, live: live)
}

@Suite struct NotificationPlannerTests {
    let context = NotificationContext(notifyWhenWaiting: true, soundAtEnd: false)
    let working = agentSession(.working)

    func plan(_ changes: [SessionChange], context: NotificationContext? = nil) -> [PlannedNotification] {
        var planner = NotificationPlanner()
        for change in changes { _ = planner.receive(change, context: context ?? self.context) }
        return planner.flush(context ?? self.context)
    }

    func reasons(_ notifications: [PlannedNotification]) -> [NotificationReason] {
        notifications.compactMap {
            guard case .session(let alert, _) = $0 else { return nil }
            return alert.reason
        }
    }

    @Test(arguments: [
        ("Bash", NotificationReason.permission), ("ExitPlanMode", .plan), ("AskUserQuestion", .question),
    ])
    func notifiesAPermissionByItsKind(tool: String, reason: NotificationReason) {
        let notifications = plan([change(working, agentSession(.waiting, permission: tool))])
        #expect(reasons(notifications) == [reason])
        #expect(notifications.first?.sessionID == "ses_1")
        #expect(notifications.first?.sound == true)
    }

    @Test func notifiesTheEndOfATurnTheEndAndAFailure() {
        #expect(reasons(plan([change(working, agentSession(.waiting))])) == [.reply])
        #expect(reasons(plan([change(working, agentSession(.done))])) == [.completed])
        #expect(reasons(plan([change(working, agentSession(.failed))])) == [.failed])
        #expect(plan([change(agentSession(.waiting), working)]).isEmpty)
        #expect(plan([change(nil, agentSession(.starting))]).isEmpty)
    }

    @Test func notifiesNothingThatCatchesUp() {
        #expect(plan([change(working, agentSession(.waiting), live: false)]).isEmpty)
        #expect(plan([change(nil, agentSession(.done), live: false)]).isEmpty)
    }

    @Test func notifiesASessionOnceWhileItStaysTheSame() {
        let waiting = agentSession(.waiting, permission: "Bash")
        var renamed = waiting
        renamed.title = "Fix the login redirect"
        var planner = NotificationPlanner()
        _ = planner.receive(change(working, waiting), context: context)
        #expect(planner.flush(context).count == 1)

        _ = planner.receive(change(waiting, renamed), context: context)
        _ = planner.receive(change(renamed, renamed), context: context)
        #expect(!planner.hasHeld)
        #expect(planner.flush(context).isEmpty)
    }

    @Test func notifiesASecondPermissionInARow() {
        let first = agentSession(.waiting, permission: "Bash", request: "req_1")
        let second = agentSession(.waiting, permission: "Edit", request: "req_2")
        var planner = NotificationPlanner()
        _ = planner.receive(change(working, first), context: context)
        _ = planner.flush(context)

        #expect(planner.receive(change(first, second), context: context) == ["ses_1"])
        #expect(reasons(planner.flush(context)) == [.permission])
    }

    @Test func notifiesEachQuestionOfParallelToolCallsOnce() {
        let first = agentSession(.waiting, permission: "Bash", request: "req_1")
        var both = first
        both.pendingPermissions.append(
            .with {
                $0.requestID = "req_2"
                $0.toolName = "AskUserQuestion"
            })
        var second = both
        second.pendingPermissions.removeFirst()
        var planner = NotificationPlanner()
        _ = planner.receive(change(working, first), context: context)
        _ = planner.flush(context)

        _ = planner.receive(change(first, both), context: context)
        #expect(reasons(planner.flush(context)) == [.question])
        #expect(planner.receive(change(both, second), context: context).isEmpty)
        #expect(planner.flush(context).isEmpty)
    }

    @Test func notifiesNothingAgainWhenTheNewestQuestionIsAnsweredFirst() {
        let first = agentSession(.waiting, permission: "Bash", request: "req_1")
        var both = first
        both.pendingPermissions.append(
            .with {
                $0.requestID = "req_2"
                $0.toolName = "AskUserQuestion"
            })
        var planner = NotificationPlanner()
        _ = planner.receive(change(working, first), context: context)
        _ = planner.flush(context)
        _ = planner.receive(change(first, both), context: context)
        #expect(planner.flush(context).count == 1)

        #expect(planner.receive(change(both, first), context: context).isEmpty)
        #expect(planner.flush(context).isEmpty)
        #expect(planner.receive(change(first, working), context: context) == ["ses_1"])
    }

    @Test func notifiesACallOnceAcrossARestartOfTheAgent() {
        let waiting = agentSession(.waiting, permission: "Bash")
        let interrupted = agentSession(.interrupted)
        let starting = agentSession(.starting)
        var planner = NotificationPlanner()
        _ = planner.receive(change(working, waiting), context: context)
        #expect(planner.flush(context).count == 1)

        #expect(planner.receive(change(waiting, interrupted), context: context).isEmpty)
        #expect(planner.receive(change(interrupted, starting), context: context).isEmpty)
        #expect(planner.receive(change(starting, waiting), context: context).isEmpty)
        #expect(planner.flush(context).isEmpty)

        #expect(planner.receive(change(waiting, working), context: context) == ["ses_1"])
        _ = planner.receive(change(working, waiting), context: context)
        #expect(reasons(planner.flush(context)) == [.permission])

        _ = planner.receive(change(waiting, interrupted), context: context)
        #expect(planner.receive(change(interrupted, working), context: context) == ["ses_1"])
    }

    @Test func coalescesABurstIntoTheLastCallOfEachSession() {
        let waiting = agentSession(.waiting)
        let done = agentSession(.done)
        let notifications = plan([
            change(working, waiting), change(waiting, working), change(working, waiting), change(waiting, done),
        ])
        #expect(reasons(notifications) == [.completed])
    }

    @Test func dropsACallAnsweredBeforeTheFlush() {
        let waiting = agentSession(.waiting, permission: "Bash")
        #expect(plan([change(working, waiting), change(waiting, working)]).isEmpty)
    }

    @Test func withdrawsTheNotificationOfACallThatEnded() {
        let waiting = agentSession(.waiting, permission: "Bash")
        var planner = NotificationPlanner()
        #expect(planner.receive(change(working, waiting), context: context).isEmpty)
        #expect(planner.receive(change(waiting, working), context: context) == ["ses_1"])
        #expect(planner.receive(change(working, nil, live: false), context: context).isEmpty)
        #expect(planner.receive(change(agentSession(.done), nil, live: false), context: context) == ["ses_1"])
    }

    @Test func leavesOutTheSessionsVisibleInTheFocusedWindow() {
        let visible = NotificationContext(visibleSessionIDs: ["ses_0", "ses_1"])
        #expect(plan([change(working, agentSession(.waiting))], context: visible).isEmpty)

        var planner = NotificationPlanner()
        _ = planner.receive(change(working, agentSession(.done)), context: context)
        #expect(planner.flush(visible).isEmpty)
    }

    @Test func notifiesTheWaitsOnlyWhenTheSettingsSaySo() {
        let quiet = NotificationContext(notifyWhenWaiting: false)
        #expect(plan([change(working, agentSession(.waiting, permission: "Bash"))], context: quiet).isEmpty)
        #expect(reasons(plan([change(working, agentSession(.done))], context: quiet)) == [.completed])
    }

    @Test func playsTheSoundOfTheEndWhenTheSettingsSaySo() {
        let ended = [change(working, agentSession(.done))]
        #expect(plan(ended).first?.sound == false)
        #expect(plan(ended, context: NotificationContext(soundAtEnd: true)).first?.sound == true)
    }

    @Test func leavesOutTheSubAgentsAndTheArchived() {
        var subAgent = agentSession(.waiting)
        subAgent.parentSessionID = "ses_0"
        var archived = agentSession(.done)
        archived.archived = true
        #expect(plan([change(working, subAgent), change(working, archived)]).isEmpty)
    }

    @Test func notifiesAForkAsAnyOtherSession() {
        var fork = agentSession(.done)
        fork.forkedFromSessionID = "ses_0"
        #expect(reasons(plan([change(working, fork)])) == [.completed])
    }

    @Test func tellsManySessionsInOneNotification() {
        let sessions = ["ses_1", "ses_2", "ses_3", "ses_4"]
        let notifications = plan(
            sessions.map { change(agentSession(.working, id: $0), agentSession(.waiting, id: $0, title: "Task \($0)")) }
        )
        guard case .summary(let alerts, let sound) = notifications.first, notifications.count == 1 else {
            Issue.record("expected one summary, got \(notifications)")
            return
        }
        #expect(alerts.map(\.sessionID) == sessions)
        #expect(sound)
        #expect(notifications.first?.sessionID == nil)
        #expect(notifications.first?.isWaiting == true)
    }

    @Test func writesTheTitleAndNothingOfTheConversation() {
        let notification = plan([change(working, agentSession(.waiting, permission: "Bash"))]).first
        #expect(notification?.title == "Claude is asking for permission")
        #expect(notification?.body == "Fix the login")

        let untitled = plan([change(working, agentSession(.done, title: ""))]).first
        #expect(untitled?.title == "Session finished")
        #expect(untitled?.body == "api")
        #expect(untitled?.isWaiting == false)
    }

    @Test func writesTheSummaryOfManySessions() {
        let alerts = (1...4).map {
            SessionAlert(
                sessionID: "ses_\($0)", machineID: "m1", title: "T\($0)", folder: "api",
                reason: $0 == 4 ? .completed : .reply)
        }
        #expect(PlannedNotification.summary(alerts, sound: true).title == "4 sessions changed")
        #expect(PlannedNotification.summary(alerts, sound: true).body == "T1 · T2 · T3 · T4")
        let waiting =
            Array(alerts.prefix(3)) + [
                SessionAlert(sessionID: "ses_5", machineID: "m1", title: "", folder: "web", reason: .question)
            ]
        #expect(PlannedNotification.summary(waiting, sound: true).title == "4 sessions are waiting for you")
    }

    @Test func readsTheContextFromTheSettings() {
        var settings = SessionDefaults()
        settings.notifyWhenWaiting = false
        settings.soundAtEnd = true
        let context = NotificationContext(visibleSessionIDs: ["ses_1"], settings: settings)
        #expect(
            context == NotificationContext(visibleSessionIDs: ["ses_1"], notifyWhenWaiting: false, soundAtEnd: true))
    }
}
