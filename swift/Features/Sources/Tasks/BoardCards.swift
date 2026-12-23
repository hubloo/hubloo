import DesignSystem
import Kit

/// CardSlot is where a card dragged over a board falls: in the column of a stage, right before the card
/// of another task, or under them all.
struct CardSlot: Equatable {
    let stage: Stage
    /// before is the task whose card it comes before, nil under the last one.
    var before: String?
}

/// BoardCards are the tasks of one parent in the order of the user, which all the columns of their board
/// share: each stands in the column of its status, and keeps its rank as that status changes.
struct BoardCards {
    let tasks: [Hubloo_V1_Task]

    /// BoardCards holds tasks, listed as the service does, in the order of the settings.
    init(_ tasks: [Hubloo_V1_Task], by order: [String]) {
        self.tasks = TaskOrder.ordered(tasks, by: order)
    }

    /// column are the cards of a stage. While the card of id is dragged over slot, it stands there,
    /// whatever its status.
    func column(_ stage: Stage, moving id: String? = nil, to slot: CardSlot? = nil) -> [Hubloo_V1_Task] {
        let cards = tasks.filter { TaskPresentation.stage($0.status) == stage }
        guard let slot, let card = tasks.first(where: { $0.id == id }) else { return cards }
        var others = cards.filter { $0.id != id }
        guard slot.stage == stage else { return others }
        others.insert(card, at: others.firstIndex { $0.id == slot.before } ?? others.endIndex)
        return others
    }

    /// order are the ids of the tasks once the card of id fell in slot; nil when none moves: in its own
    /// place, or in a column without any other card, where it keeps its rank.
    func order(moving id: String, to slot: CardSlot) -> [String]? {
        let column = column(slot.stage).map(\.id)
        if let place = column.firstIndex(of: id), column.dropFirst(place + 1).first == slot.before { return nil }
        let others = column.filter { $0 != id }
        guard let last = others.last else { return nil }
        let ids = tasks.map(\.id).filter { $0 != id }
        if let before = slot.before, others.contains(before) {
            return TaskOrder.placing(id, before: before, in: ids)
        }
        // Right after the last card of the column, rather than after the tasks of the other columns.
        return TaskOrder.placing(id, before: ids.drop { $0 != last }.dropFirst().first, in: ids)
    }
}
