import DesignSystem
import FeatureCore
import Foundation
import Kit

/// TaskDeletion is a space or a task the user asked to delete, which waits for them to confirm it.
enum TaskDeletion: Equatable {
    /// A space, with how many tasks it holds at its top.
    case space(id: String, name: String, tasks: Int)
    /// A task, with how many tasks are under it.
    case task(id: String, title: String, subtasks: Int)

    init(_ space: Hubloo_V1_Space) {
        self = .space(id: space.id, name: space.name, tasks: Int(space.taskCount))
    }

    init(_ task: Hubloo_V1_Task, in tree: TaskTree) {
        self = .task(id: task.id, title: task.title, subtasks: tree.under(task.id).count)
    }

    /// confirmation is what the sheet asks.
    var confirmation: Confirmation {
        Confirmation(
            String(localized: "Delete “\(name)”?", bundle: #bundle), message: message,
            action: String(localized: "Delete", bundle: #bundle), isDestructive: true)
    }

    private var name: String {
        switch self {
        case .space(_, let name, _): name
        case .task(_, let title, _): title
        }
    }

    private var message: String {
        switch self {
        case .space(_, _, 0): String(localized: "It is empty.", bundle: #bundle)
        case .space(_, _, let count):
            String(localized: "Its \(count) tasks will be deleted for good.", bundle: #bundle)
        case .task(_, _, 0): String(localized: "It will be deleted for good.", bundle: #bundle)
        case .task(_, _, let count):
            String(localized: "Its \(count) sub-tasks will be deleted too, for good.", bundle: #bundle)
        }
    }

    /// perform deletes it, the window moving off it first, and the order of the user in settings lets go
    /// of its tasks. A refused deletion leaves it listed, where it stood.
    @MainActor
    func perform(in board: TaskBoard, navigation: TaskNavigation, settings: SettingsModel) async {
        let gone: [String]
        switch self {
        case .space(let id, _, _):
            gone = board.tree(of: id)?.tasks.map(\.id) ?? []
            guard (try? await board.deleteSpace(id)) != nil else { return }
        case .task(let id, _, _):
            let tree = board.spaceID(of: id).flatMap(board.tree)
            if let tree { navigation.leave(id, in: tree) }
            gone = [id] + (tree?.under(id).map(\.id) ?? [])
            guard (try? await board.deleteTask(id)) != nil else { return }
        }
        try? settings.update { $0.order.tasks.removeAll(where: gone.contains) }
    }
}
