import Foundation
import Kit

/// TaskChat is a chat of a task before its session: the task, what the session does for it, the machine
/// that holds the task, and the folder it starts in. The first message of the user creates the session,
/// but for a chat whose agent starts without one, which creates it as it opens.
public struct TaskChat: Hashable, Sendable {
    /// task is the task and the role of the session.
    public let task: SessionTask
    /// machineID is the machine that holds the task, the only one a chat of it runs on.
    public let machineID: String
    /// folder is the folder it starts in, nil for the one any new session would.
    public let folder: String?
    /// startID identifies the command that creates the session of a chat whose agent starts without a
    /// word of the user, so that it is created once; nil for a chat the user writes in first.
    public let startID: String?

    /// TaskChat is a chat of task, on machineID and in folder, which startID makes start on its own.
    public init(task: SessionTask, machineID: String, folder: String?, startID: String? = nil) {
        self.task = task
        self.machineID = machineID
        self.folder = folder
        self.startID = startID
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

    /// intention is the chat whose agent starts on the intention of the task taskID of board without a
    /// word of the user, created by the command startID, where a new chat of the task starts; language is
    /// the one the app shows. Nil while the board does not hold the task.
    @MainActor
    public static func intention(
        of taskID: String, in board: TaskBoard, startID: String,
        language: String = Bundle.main.preferredLocalizations.first ?? ""
    ) -> TaskChat? {
        new(of: taskID, in: board).map {
            TaskChat(
                task: SessionTask(id: taskID, start: .intention, language: language), machineID: $0.machineID,
                folder: $0.folder, startID: startID)
        }
    }

    /// isSmall says it is the small chat beside the page of the task.
    public var isSmall: Bool { task.role == .panel }
}
