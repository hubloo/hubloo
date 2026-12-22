import DesignSystem
import Kit

/// TaskGraph lays out what the sub-tasks of a task wait for: each in the column after the last of
/// those it waits for, in the order of the sub-tasks. A task from elsewhere one of them waits for
/// stands in the first column.
struct TaskGraph: Equatable {
    let nodes: [LinkGraph.Node]
    let links: [LinkGraph.Link]

    init(of parentID: String, in tree: TaskTree) {
        let subtasks = tree.subtasks(of: parentID)
        let ids = Set(subtasks.map(\.id))
        var outside: [String] = []
        for id in subtasks.flatMap(\.waitsForIds) where !ids.contains(id) && !outside.contains(id) {
            if tree.task(id) != nil { outside.append(id) }
        }
        var columns: [String: Int] = [:]
        func column(of task: Hubloo_V1_Task) -> Int {
            if let known = columns[task.id] { return known }
            // The service refuses a cycle; were one to come, a task met again would not loop.
            columns[task.id] = 0
            let before = task.waitsForIds.compactMap { id -> Int? in
                if ids.contains(id) { return tree.task(id).map(column) }
                return outside.contains(id) ? 0 : nil
            }
            let column = before.max().map { $0 + 1 } ?? 0
            columns[task.id] = column
            return column
        }
        var rows: [Int: Int] = [:]
        func node(_ task: Hubloo_V1_Task, column: Int, isOutside: Bool) -> LinkGraph.Node {
            defer { rows[column, default: 0] += 1 }
            return LinkGraph.Node(
                id: task.id, title: task.title, stage: TaskPresentation.stage(task.status), column: column,
                row: rows[column, default: 0], isOutside: isOutside)
        }
        nodes =
            subtasks.map { node($0, column: column(of: $0), isOutside: false) }
            + outside.compactMap(tree.task).map { node($0, column: 0, isOutside: true) }
        links = subtasks.flatMap { task in
            task.waitsForIds.filter { ids.contains($0) || outside.contains($0) }
                .map { LinkGraph.Link(from: $0, to: task.id) }
        }
    }
}
