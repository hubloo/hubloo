import Foundation
import Synchronization
import Testing

@testable import Kit

/// What the dispatcher asked of the notifier, in order.
@MainActor final class FakeNotifier {
    var outputs: [NotificationOutput] = []

    var posted: [PlannedNotification] {
        outputs.compactMap {
            guard case .post(let notification) = $0 else { return nil }
            return notification
        }
    }
}

@MainActor @Suite struct NotificationDispatcherTests {
    let sleeper = ManualSleeper()
    let notifier = FakeNotifier()
    let working = agentSession(.working)

    func makeDispatcher(context: @escaping @MainActor () -> NotificationContext = { NotificationContext() })
        -> NotificationDispatcher
    {
        NotificationDispatcher(window: .seconds(1), context: context, sleep: sleeper.sleep) { [notifier] in
            notifier.outputs.append($0)
        }
    }

    @Test func holdsABurstForTheWindowThenPostsIt() async {
        let dispatcher = makeDispatcher()
        dispatcher.receive(change(working, agentSession(.waiting)))
        dispatcher.receive(change(agentSession(.working, id: "ses_2"), agentSession(.done, id: "ses_2")))
        await eventually("the window") { sleeper.pending == [.seconds(1)] }
        #expect(notifier.outputs.isEmpty)

        await sleeper.fire(.seconds(1))

        await eventually("the flush") { notifier.posted.count == 2 }
        #expect(notifier.posted.map(\.sessionID) == ["ses_1", "ses_2"])
        #expect(sleeper.requested == [.seconds(1)])
    }

    @Test func withdrawsAtOnceWhatNoLongerHolds() {
        let dispatcher = makeDispatcher()
        let waiting = agentSession(.waiting, permission: "Bash")
        dispatcher.receive(change(working, waiting))
        dispatcher.receive(change(waiting, working))
        dispatcher.flush()

        #expect(notifier.outputs == [.withdraw(["ses_1"])])
    }

    @Test func readsTheContextWhenItFlushes() {
        let visible = Mutex<Set<String>>([])
        let dispatcher = makeDispatcher { NotificationContext(visibleSessionIDs: visible.withLock { $0 }) }
        dispatcher.receive(change(working, agentSession(.waiting)))
        visible.withLock { $0 = ["ses_2", "ses_1"] }
        dispatcher.flush()

        #expect(notifier.outputs.isEmpty)
    }

    @Test func followsTheChangesOfAStore() async {
        let store = Store(sleep: sleeper.sleep)
        let dispatcher = makeDispatcher()
        let changes = store.sessionChanges()
        let following = Task { await dispatcher.run(changes) }
        defer { following.cancel() }
        store.apply(.hello(.with { $0.cursor = 1 }), from: "m1")
        store.apply(sessionEvent(1, working), from: "m1")
        store.apply(sessionEvent(2, agentSession(.done)), from: "m1")

        await eventually("the window") { sleeper.pending.contains(.seconds(1)) }
        await sleeper.fire(.seconds(1))
        await eventually("the notification") { notifier.posted.count == 1 }
        #expect(notifier.posted.first?.title == "Session finished")
    }
}
