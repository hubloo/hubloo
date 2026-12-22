/// TaskTree is the tasks of a space by their places, as the service lists them: those of one parent
/// in their order.
public struct TaskTree: Sendable, Equatable {
    /// tasks are the tasks of the space, whatever their depth.
    public let tasks: [Hubloo_V1_Task]
    private let byID: [String: Hubloo_V1_Task]
    private let children: [String: [String]]

    /// TaskTree holds tasks.
    public init(_ tasks: [Hubloo_V1_Task] = []) {
        self.tasks = tasks
        byID = Dictionary(tasks.map { ($0.id, $0) }) { $1 }
        children = Dictionary(grouping: tasks, by: \.parentID).mapValues { $0.map(\.id) }
    }

    /// task is the task of an id, nil when the space does not hold it.
    public func task(_ id: String) -> Hubloo_V1_Task? { byID[id] }

    /// top are the tasks at the top of the space.
    public var top: [Hubloo_V1_Task] { subtasks(of: "") }

    /// subtasks are the direct sub-tasks of a task.
    public func subtasks(of id: String) -> [Hubloo_V1_Task] {
        (children[id] ?? []).compactMap { byID[$0] }
    }

    /// under are all the tasks under a task, whatever their depth.
    public func under(_ id: String) -> [Hubloo_V1_Task] {
        subtasks(of: id).flatMap { [$0] + under($0.id) }
    }

    /// path are the tasks above a task, from the top.
    public func path(to id: String) -> [Hubloo_V1_Task] {
        var path: [Hubloo_V1_Task] = []
        var parent = byID[id]?.parentID ?? ""
        while let task = byID[parent] {
            path.insert(task, at: 0)
            parent = task.parentID
        }
        return path
    }

    /// folders are the folders a task touches: its own, then those of the tasks under it, each once.
    public func folders(of id: String) -> [Hubloo_V1_TaskFolder] {
        guard let task = byID[id] else { return [] }
        var paths: Set<String> = []
        return ([task] + under(id)).flatMap(\.folders).filter { paths.insert($0.path).inserted }
    }

    /// waits are the tasks a task still waits for: those not done.
    public func waits(of id: String) -> [Hubloo_V1_Task] {
        (byID[id]?.waitsForIds ?? []).compactMap { byID[$0] }.filter { $0.status != .done }
    }

    /// replacing is the tree with task in place of the one it holds under its id.
    func replacing(_ task: Hubloo_V1_Task) -> TaskTree {
        TaskTree(tasks.map { $0.id == task.id ? task : $0 })
    }
}
