/// WaitingTasks is the tasks that wait for the user: their titles, by their ids.
public struct WaitingTasks: Sendable, Equatable {
    /// The tasks that wait for an answer, those a sub-task alone keeps waiting left out.
    public var blocked: [String: String]
    /// The tasks that are done and wait for a person to look at them.
    public var toReview: [String: String]

    public init(blocked: [String: String] = [:], toReview: [String: String] = [:]) {
        self.blocked = blocked
        self.toReview = toReview
    }

    /// Whether what session says at the end of a turn is for the user. An agent of the execution of a
    /// task leaves the hand to another then, unless its task waits for the user.
    public func call(_ session: Hubloo_V1_Session) -> Bool {
        guard session.isOfExecution else { return true }
        if blocked[session.taskID] != nil { return true }
        return session.taskRole == .orchestrator && toReview[session.taskID] != nil
    }

    /// The alert to send for the end of a turn of session, of the execution of a task; nil while its
    /// task does not wait. The chat that leads the execution speaks for the task, whose title it takes.
    func alert(_ alert: SessionAlert, of session: Hubloo_V1_Session) -> SessionAlert? {
        guard session.taskRole == .orchestrator else { return blocked[session.taskID] == nil ? nil : alert }
        if let title = blocked[session.taskID] { return alert.telling(.reply, of: title) }
        return toReview[session.taskID].map { alert.telling(.review, of: $0) }
    }
}

extension SessionAlert {
    fileprivate func telling(_ reason: NotificationReason, of title: String) -> SessionAlert {
        SessionAlert(sessionID: sessionID, machineID: machineID, title: title, folder: folder, reason: reason)
    }
}

extension TaskBoard {
    /// waiting is the tasks that wait for the user, in every space.
    public var waiting: WaitingTasks {
        var waiting = WaitingTasks()
        for tree in trees.values {
            for task in tree.tasks {
                switch task.status {
                case .blocked where !tree.subtasks(of: task.id).contains { $0.status == .blocked }:
                    waiting.blocked[task.id] = task.title
                case .review: waiting.toReview[task.id] = task.title
                case .unspecified, .todo, .running, .blocked, .done, .UNRECOGNIZED: break
                }
            }
        }
        return waiting
    }
}

extension Hubloo_V1_Session {
    /// Whether the session is of the execution of a task: the one that leads it, that of a sub-task
    /// or that of a review.
    var isOfExecution: Bool {
        switch taskRole {
        case .orchestrator, .worker, .reviewer: true
        case .unspecified, .chat, .panel, .UNRECOGNIZED: false
        }
    }
}
