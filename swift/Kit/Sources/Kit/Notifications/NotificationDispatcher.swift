import Foundation

/// NotificationOutput is what the NotificationDispatcher asks of the notifier of the app.
public enum NotificationOutput: Sendable, Equatable {
    /// Send a notification.
    case post(PlannedNotification)
    /// Remove the notifications of these sessions: they no longer call for the user as they said.
    case withdraw(Set<String>)
}

/// NotificationDispatcher runs a NotificationPlanner over the changes of the sessions of a Store.
/// It holds what the planner keeps for window after the first change, so that a burst of changes
/// ends up in one flush, and reads the context of the app, the settings and the session visible,
/// as it decides.
@MainActor
public final class NotificationDispatcher {
    private var planner: NotificationPlanner
    private let window: Duration
    private let context: @MainActor () -> NotificationContext
    private let sleep: MachineConnection.Sleep
    private let output: @MainActor (NotificationOutput) -> Void
    private var flushTask: Task<Void, Never>?

    /// Creates a dispatcher that hands what the notifier should do to output. sleep is replaced by
    /// the tests.
    public init(
        planner: NotificationPlanner = NotificationPlanner(), window: Duration = .seconds(1),
        context: @escaping @MainActor () -> NotificationContext,
        sleep: @escaping MachineConnection.Sleep = SystemClock.sleep,
        output: @escaping @MainActor (NotificationOutput) -> Void
    ) {
        self.planner = planner
        self.window = window
        self.context = context
        self.sleep = sleep
        self.output = output
    }

    /// Follows changes until they end or the task running it is cancelled.
    public func run(_ changes: AsyncStream<SessionChange>) async {
        for await change in changes {
            receive(change)
        }
        flushTask?.cancel()
        flushTask = nil
    }

    /// Takes one change of a session in.
    public func receive(_ change: SessionChange) {
        let stale = planner.receive(change, context: context())
        if !stale.isEmpty { output(.withdraw(stale)) }
        if planner.hasHeld { flushLater() }
    }

    /// Takes in that the tasks that wait for the user changed: the end of a turn held for its task may
    /// call for the user now.
    public func tasksChanged() {
        flushLater()
    }

    private func flushLater() {
        guard flushTask == nil else { return }
        let sleep = sleep
        let window = window
        flushTask = Task { [weak self] in
            guard (try? await sleep(window)) != nil else { return }
            self?.flush()
        }
    }

    /// Sends what the planner held, right away.
    public func flush() {
        flushTask?.cancel()
        flushTask = nil
        for notification in planner.flush(context()) {
            output(.post(notification))
        }
    }
}
