import Foundation
import Testing

@testable import Kit

/// The sessions of the execution of a task, which leave the hand to each other at the end of a turn.
@MainActor @Suite struct NotificationTaskTests {
    private func session(_ state: Hubloo_V1_SessionState, _ role: Hubloo_V1_TaskRole, permission: String? = nil)
        -> Hubloo_V1_Session
    {
        var session = agentSession(state, title: "Its chat", permission: permission)
        session.taskID = "tsk_1"
        session.taskRole = role
        return session
    }

    private func ended(_ role: Hubloo_V1_TaskRole) -> SessionChange {
        change(session(.working, role), session(.waiting, role))
    }

    private func told(_ notifications: [PlannedNotification]) -> [String] {
        notifications.map { "\($0.title): \($0.body)" }
    }

    private let nothing = NotificationContext()
    private let blocked = NotificationContext(tasks: WaitingTasks(blocked: ["tsk_1": "The task"]))
    private let toReview = NotificationContext(tasks: WaitingTasks(toReview: ["tsk_1": "The task"]))

    @Test(arguments: [Hubloo_V1_TaskRole.orchestrator, .worker, .reviewer])
    func theEndOfATurnTellsNothingWhileTheTaskGoesOn(role: Hubloo_V1_TaskRole) {
        var planner = NotificationPlanner()
        _ = planner.receive(ended(role), context: nothing)
        #expect(planner.flush(nothing).isEmpty)

        _ = planner.receive(change(session(.waiting, role), session(.working, role)), context: nothing)
        #expect(planner.flush(blocked).isEmpty, "the agent works again: its task no longer waits for it")
    }

    @Test func theEndOfATurnIsToldOnceItsTaskIsBlocked() {
        var planner = NotificationPlanner()
        _ = planner.receive(ended(.worker), context: nothing)
        #expect(planner.flush(nothing).isEmpty)

        #expect(told(planner.flush(blocked)) == ["Claude is waiting for your reply: Its chat"])
        #expect(planner.flush(blocked).isEmpty, "told once")
    }

    @Test func theChatThatLeadsTheExecutionSpeaksForTheTask() {
        var planner = NotificationPlanner()
        _ = planner.receive(ended(.orchestrator), context: blocked)
        #expect(told(planner.flush(blocked)) == ["Claude is waiting for your reply: The task"])

        planner = NotificationPlanner()
        _ = planner.receive(ended(.orchestrator), context: toReview)
        #expect(told(planner.flush(toReview)) == ["A task is ready for you to review: The task"])
    }

    @Test func anAgentWhoseWorkIsToReviewTellsNothing() {
        var planner = NotificationPlanner()
        _ = planner.receive(ended(.worker), context: toReview)
        _ = planner.receive(ended(.reviewer), context: toReview)
        #expect(planner.flush(toReview).isEmpty)
    }

    @Test func aPermissionAndAFailureAreToldWhateverTheTask() {
        for (state, permission) in [(Hubloo_V1_SessionState.waiting, "Bash"), (.failed, nil)] {
            var planner = NotificationPlanner()
            let after = session(state, .worker, permission: permission)
            _ = planner.receive(change(session(.working, .worker), after), context: nothing)
            #expect(planner.flush(nothing).count == 1)
        }
    }

    @Test func aChatOfATaskTellsTheEndOfItsTurns() {
        var planner = NotificationPlanner()
        _ = planner.receive(ended(.chat), context: nothing)
        #expect(planner.flush(nothing).count == 1)
    }

    @Test func theDispatcherLooksAgainWhenTheTasksChange() async {
        let sleeper = ManualSleeper()
        let notifier = FakeNotifier()
        var context = nothing
        let dispatcher = NotificationDispatcher(
            window: .seconds(1), context: { context }, sleep: sleeper.sleep, output: { notifier.outputs.append($0) })
        dispatcher.receive(ended(.worker))
        dispatcher.flush()
        #expect(notifier.posted.isEmpty)

        context = blocked
        dispatcher.tasksChanged()
        await eventually("the window") { sleeper.pending == [.seconds(1)] }
        await sleeper.fire(.seconds(1))
        await eventually("the notification") { notifier.posted.count == 1 }
    }
}
