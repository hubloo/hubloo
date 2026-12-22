import Foundation
import Kit

/// TaskChat is a chat of a task before its first message, which creates its session: the task, what
/// the session does for it, the machine that holds the task, and the folder it starts in.
public struct TaskChat: Hashable, Sendable {
    /// task is the task and the role of the session.
    public let task: SessionTask
    /// machineID is the machine that holds the task, the only one a chat of it runs on.
    public let machineID: String
    /// folder is the folder it starts in, nil for the one any new session would.
    public let folder: String?

    /// TaskChat is a chat of task, on machineID and in folder.
    public init(task: SessionTask, machineID: String, folder: String?) {
        self.task = task
        self.machineID = machineID
        self.folder = folder
    }

    /// new is a new chat of the task taskID of board, in the first folder of the task when it has
    /// one; nil while the board does not hold the task.
    @MainActor
    public static func new(of taskID: String, in board: TaskBoard) -> TaskChat? {
        guard let machineID = board.machineID, let tree = board.spaceID(of: taskID).flatMap(board.tree) else {
            return nil
        }
        return TaskChat(
            task: SessionTask(id: taskID), machineID: machineID, folder: tree.folders(of: taskID).first?.path)
    }

    /// small is the small chat beside the page of the task taskID of board, which works in the first
    /// folder of the task, or in home, the home folder; nil while the board does not hold the task.
    @MainActor
    public static func small(
        of taskID: String, in board: TaskBoard, home: String = NSHomeDirectory()
    ) -> TaskChat? {
        new(of: taskID, in: board).map {
            TaskChat(task: SessionTask(id: taskID, role: .panel), machineID: $0.machineID, folder: $0.folder ?? home)
        }
    }

    /// isSmall says it is the small chat beside the page of the task.
    public var isSmall: Bool { task.role == .panel }
}
