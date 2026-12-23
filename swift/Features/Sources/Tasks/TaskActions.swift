import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// TaskActions is what the page of a task offers to do beside its title, each only when there is
/// something for it to do. A new chat is always offered.
struct TaskActions: Equatable {
    /// Execution is what the page offers of the execution of the sub-tasks.
    enum Execution: Equatable {
        case start
        case pause
        case resume
    }

    /// sessionID is the chat "Open the chat" opens, nil without one.
    let sessionID: String?
    /// execution is what the execution offers, nil for nothing.
    let execution: Execution?
    /// approves says the task waits for someone to approve it.
    let approves: Bool

    /// TaskActions is what task of tree offers. An execution starts while a sub-task is to do, none
    /// of them holding sub-tasks of its own, which are launched from their page, and pauses or
    /// resumes until it ended; a task to review is approved first.
    init(of task: Hubloo_V1_Task, in tree: TaskTree) {
        sessionID = task.sessionID.isEmpty ? nil : task.sessionID
        approves = task.status == .review
        switch task.hasExecution ? task.execution.state : .ended {
        case .running: execution = .pause
        case .paused: execution = .resume
        case .ended, .unspecified, .UNRECOGNIZED:
            let subtasks = tree.subtasks(of: task.id)
            let isReady =
                subtasks.contains { TaskPresentation.stage($0.status) == .todo }
                && subtasks.allSatisfy { tree.subtasks(of: $0.id).isEmpty }
            execution = isReady && !approves ? .start : nil
        }
    }
}

/// ExecutionSettings are the settings the sessions of an execution start with: those of the user, as
/// builder takes them with their secrets, for the machine whose key pins says it holds.
struct ExecutionSettings {
    let settings: AppSettings
    let builder: SessionSettingsBuilder
    let pins: any PinnedKeys

    /// prepared are the settings as they go to the machine of the tasks, as those of a new session do
    /// (Store.prepare).
    @MainActor
    func prepared(in store: Store) async throws -> PreparedSnapshot {
        let machineID = store.tasks.machineID ?? ""
        return try await store.prepare(
            builder.build(from: settings), for: machineID, pinnedKeyID: pins.pinnedKeyID(of: machineID))
    }
}

/// ExecutionControl sends the commands on the execution of a task, and says while one is on its way
/// and why the last one did not go through.
@MainActor @Observable
final class ExecutionControl {
    /// isSending says a command is on its way: a start prepares the settings, then waits for the
    /// service to open the session that drives it.
    private(set) var isSending = false
    /// failure is what the page says of a command refused.
    var failure: String?

    /// start has the sub-tasks to do of the task taskID done, by who mode says, with settings.
    func start(
        _ taskID: String, mode: Hubloo_V1_TaskExecutionMode, in store: Store, settings: ExecutionSettings
    ) async {
        await send(String(localized: "The execution could not start", bundle: #bundle)) {
            let prepared = try await settings.prepared(in: store)
            try await store.tasks.startExecution(of: taskID, mode: mode, settings: prepared)
        }
    }

    /// pause starts no new sub-task of the task taskID.
    func pause(_ taskID: String, in store: Store) async {
        await send(String(localized: "The execution could not be paused", bundle: #bundle)) {
            try await store.tasks.pauseExecution(of: taskID)
        }
    }

    /// resume goes on with the paused execution of the task taskID.
    func resume(_ taskID: String, in store: Store) async {
        await send(String(localized: "The execution could not resume", bundle: #bundle)) {
            try await store.tasks.resumeExecution(of: taskID)
        }
    }

    /// send runs command alone, and says why the service refused it, that the keys of the machine
    /// failed their checks, or message for any other failure.
    private func send(_ message: String, _ command: () async throws -> Void) async {
        guard !isSending else { return }
        isSending = true
        defer { isSending = false }
        do {
            try await command()
        } catch {
            let reason = SendFailure(error)
            failure = reason == .keysUnproven ? reason.text : Self.refusal(error) ?? message
        }
    }

    /// refusal is why the service refused a command on an execution, nil for a failure it does not
    /// explain.
    private static func refusal(_ error: any Error) -> String? {
        switch (error as? APIError)?.code {
        case "EXECUTION_RUNNING": String(localized: "The execution is already running", bundle: #bundle)
        case "EXECUTION_NOT_RUNNING": String(localized: "The execution is over", bundle: #bundle)
        case "NOTHING_TO_EXECUTE": String(localized: "No sub-task can start", bundle: #bundle)
        case "TASK_WITHOUT_FOLDER": String(localized: "The task has no folder", bundle: #bundle)
        default: nil
        }
    }
}

/// TaskActionBar is the row of buttons beside the title of a task: what its execution offers, its
/// chat, a new one, what moves it on, in black, then what is done rarely.
struct TaskActionBar: View {
    let task: Hubloo_V1_Task
    let tree: TaskTree
    let builder: SessionSettingsBuilder
    /// work runs what works on the task, once it has its folders.
    let work: (@escaping @MainActor () -> Void) -> Void
    let delete: () -> Void
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation
    @Environment(\.pinnedKeys) private var pinnedKeys
    @State private var control = ExecutionControl()

    var body: some View {
        @Bindable var control = control
        let actions = TaskActions(of: task, in: tree)
        HStack(spacing: Spacing.s) {
            if actions.execution == .pause {
                ActionButton(String(localized: "Pause", bundle: #bundle), isRunning: control.isSending) {
                    Task { await control.pause(task.id, in: store) }
                }
            } else if actions.execution == .resume {
                ActionButton(String(localized: "Resume", bundle: #bundle), isRunning: control.isSending) {
                    Task { await control.resume(task.id, in: store) }
                }
            }
            if let sessionID = actions.sessionID {
                ActionButton(String(localized: "Open the chat", bundle: #bundle)) {
                    navigation.openFromTasks(sessionID)
                }
            }
            ActionButton(String(localized: "New chat", bundle: #bundle)) {
                work { navigation.startNewChat(of: task.id, in: store.tasks) }
            }
            if actions.approves {
                ActionButton(String(localized: "Approve", bundle: #bundle), style: .primary) {
                    navigation.tasks.sendStatus(.done, of: task.id, to: store.tasks)
                }
            }
            if actions.execution == .start {
                ActionMenu(
                    String(localized: "Start the execution", bundle: #bundle), isRunning: control.isSending
                ) { close in
                    MenuItem(String(localized: "In a chat", bundle: #bundle)) {
                        close()
                        work { start(.chat) }
                    }
                    MenuItem(String(localized: "With agents", bundle: #bundle)) {
                        close()
                        work { start(.agents) }
                    }
                }
            }
            OverflowMenu { close in
                MenuItem(String(localized: "Delete", bundle: #bundle)) {
                    close()
                    delete()
                }
            }
        }
        .fixedSize()
        .confirmation(control.failure.map { .alert($0) }, subject: $control.failure) { _ in }
    }

    private func start(_ mode: Hubloo_V1_TaskExecutionMode) {
        let settings = ExecutionSettings(settings: settings.settings, builder: builder, pins: pinnedKeys)
        Task { await control.start(task.id, mode: mode, in: store, settings: settings) }
    }
}

extension TaskNavigation {
    /// sendStatus sets the status of the task taskID of board, from its menu or its button.
    @discardableResult
    func sendStatus(_ status: Hubloo_V1_TaskStatus, of taskID: String, to board: TaskBoard) -> Task<Void, Never> {
        send(String(localized: "The status could not be changed", bundle: #bundle)) {
            try await board.updateTask(taskID) { $0.status = status }
        }
    }

    /// sendOrder runs place, which moves a space dragged in the sidebar.
    @discardableResult
    func sendOrder(_ place: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        send(String(localized: "The order could not be changed", bundle: #bundle), place)
    }

    /// keepOrder writes ids, the tasks of one parent as the user ordered them, in settings, and returns
    /// whether it could; when it could not, it says so and they keep the order they had.
    @discardableResult
    func keepOrder(_ ids: [String], in settings: SettingsModel) -> Bool {
        do {
            try settings.update { $0.order.tasks = TaskOrder.recording(ids, in: $0.order.tasks) }
            return true
        } catch {
            failure = String(localized: "The order could not be changed", bundle: #bundle)
            return false
        }
    }

    /// dropCard puts the task taskID, dragged among cards, where its card fell: its place is written in
    /// settings, and its status goes to the service when the column is another, never otherwise, since
    /// one set by hand may stop agents. Both show at once, and go back together when the service refuses.
    func dropCard(
        _ taskID: String, in slot: CardSlot, among cards: BoardCards, on board: TaskBoard, settings: SettingsModel
    ) {
        guard let task = cards.tasks.first(where: { $0.id == taskID }) else { return }
        let former = settings.settings.order.tasks
        if let ids = cards.order(moving: taskID, to: slot), !keepOrder(ids, in: settings) { return }
        guard TaskPresentation.stage(task.status) != slot.stage else { return }
        let written = settings.settings.order.tasks
        // At once: the card would show in its former column until the task started.
        Task.immediate {
            do {
                try await board.moveTask(taskID, to: TaskPresentation.status(slot.stage))
            } catch {
                try? settings.update {
                    let order = $0.order.tasks
                    // What the user moved meanwhile stays.
                    $0.order.tasks =
                        order == written
                        ? former : TaskOrder.returning(taskID, as: cards.tasks.map(\.id), in: order)
                }
                failure = String(localized: "The status could not be changed", bundle: #bundle)
            }
        }
    }
}

extension Navigation {
    /// startNewChat opens a new chat of the task taskID of board, which its first message creates.
    func startNewChat(of taskID: String, in board: TaskBoard) {
        guard let chat = TaskChat.new(of: taskID, in: board) else { return }
        startNewSession(for: chat)
    }
}
