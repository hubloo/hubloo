import DesignSystem
import Kit

/// TaskOrder is the order the user gave to the tasks by dragging them, kept in their settings
/// (ManualOrder.tasks): the boards and the sidebar show the tasks of one parent in it. The service keeps
/// an order of its own, which the tasks the user never moved follow.
enum TaskOrder {
    /// ordered lays out the tasks of one parent, listed as the service does, in order. Those order does
    /// not know go above the others when the service lists them before all of these, as a new task of a
    /// space, and under them otherwise, as a new sub-task.
    static func ordered(_ tasks: [Hubloo_V1_Task], by order: [String]) -> [Hubloo_V1_Task] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }) { first, _ in first }
        guard let first = tasks.firstIndex(where: { rank[$0.id] != nil }) else { return tasks }
        let known = tasks.filter { rank[$0.id] != nil }
        return tasks[..<first] + known.sorted { (rank[$0.id] ?? 0) < (rank[$1.id] ?? 0) }
            + tasks[first...].filter { rank[$0.id] == nil }
    }

    /// placing is ids with id right before other, or last.
    static func placing(_ id: String, before other: String?, in ids: [String]) -> [String] {
        var ids = ids.filter { $0 != id }
        ids.insert(id, at: other.flatMap(ids.firstIndex) ?? ids.endIndex)
        return ids
    }

    /// recording is order once the tasks of one parent stand as ids: they come first, so that the tasks
    /// moved longest ago are those a full order lets go of.
    static func recording(_ ids: [String], in order: [String]) -> [String] {
        let placed = Set(ids)
        return ids + order.filter { !placed.contains($0) }
    }

    /// returning is order with id back where it stood among former, the tasks of its parent, whatever
    /// moved since: right before the first that followed it, else right after the last one before it.
    /// Without any of them, order lets go of it.
    static func returning(_ id: String, as former: [String], in order: [String]) -> [String] {
        var order = order.filter { $0 != id }
        guard let place = former.firstIndex(of: id) else { return order }
        if let next = former[(place + 1)...].lazy.compactMap(order.firstIndex).first {
            order.insert(id, at: next)
        } else if let previous = former[..<place].reversed().lazy.compactMap(order.firstIndex).first {
            order.insert(id, at: previous + 1)
        }
        return order
    }
}
