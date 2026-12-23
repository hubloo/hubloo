import Foundation
import Kit

/// TaskLookup names the task a session is a chat of, and what that task belongs to, as the lists of
/// the chats show it where the folder of another chat stands.
public struct TaskLookup: Sendable, Equatable {
    /// spaces are the names of the spaces, by id.
    private let spaces: [String: String]
    private let trees: [TaskTree]
    /// waiting are the tasks that wait for the user.
    private let waiting: WaitingTasks

    /// TaskLookup knows spaces, their tasks and those that wait for the user; an empty one knows no
    /// task.
    public init(spaces: [Hubloo_V1_Space] = [], trees: [TaskTree] = [], waiting: WaitingTasks = WaitingTasks()) {
        self.spaces = Dictionary(spaces.map { ($0.id, $0.name) }) { $1 }
        self.trees = trees
        self.waiting = waiting
    }

    /// TaskLookup knows what board holds.
    @MainActor
    public init(_ board: TaskBoard) {
        self.init(spaces: board.spaces ?? [], trees: Array(board.trees.values), waiting: board.waiting)
    }

    /// call tells whether what session says is for the user, and not for the other agents of its task.
    public func call(_ session: Hubloo_V1_Session) -> Bool { waiting.call(session) }

    /// Execution is the task whose sub-tasks agents do, as one row of the lists shows it.
    public struct Execution: Sendable, Equatable {
        /// task is the task, with its execution.
        public let task: Hubloo_V1_Task
        /// subtasks are the ids of its sub-tasks, in their order.
        public let subtasks: [String]
        /// done is how many of them are done.
        public let done: Int
    }

    /// execution is the execution session works for, as the agent of a sub-task, the one that drives it or
    /// a reviewer; nil for any other session, a chat of the user included, and while the task is not known.
    public func execution(of session: Hubloo_V1_Session) -> Execution? {
        guard [.orchestrator, .worker, .reviewer].contains(session.taskRole),
            let tree = trees.first(where: { $0.task(session.taskID) != nil }), let task = tree.task(session.taskID),
            let root = session.taskRole == .worker ? tree.task(task.parentID) : task, root.hasExecution
        else { return nil }
        let subtasks = tree.subtasks(of: root.id)
        return Execution(task: root, subtasks: subtasks.map(\.id), done: subtasks.count { $0.status == .done })
    }

    /// place is the task of session after those above it, "Share a ride › Dev": the name of the task
    /// is left out when the chat already has it as its title, leaving what it belongs to, the space
    /// for a task at the top. Nil for a session without a task, or whose task is not known.
    public func place(of session: Hubloo_V1_Session) -> String? {
        guard !session.taskID.isEmpty, let tree = trees.first(where: { $0.task(session.taskID) != nil }),
            let task = tree.task(session.taskID)
        else { return nil }
        var path = tree.path(to: task.id).map(\.title)
        if SessionPresentation.title(of: session) != task.title { path.append(task.title) }
        return path.isEmpty ? spaces[task.spaceID] : path.joined(separator: " › ")
    }
}
