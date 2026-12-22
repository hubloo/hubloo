import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// TaskSidebar is the list of the sidebar while the tasks show: the spaces and what adds one, or,
/// once a task with sub-tasks opens, its sub-tasks alone under a line back, one level at a time. It
/// reads the board of the store and the navigation of the environment.
public struct TaskSidebar: View {
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @State private var deleting: TaskDeletion?

    public init() {}

    public var body: some View {
        let (board, place) = (store.tasks, navigation.tasks)
        let tree = place.spaceID.flatMap(board.tree)
        Group {
            if let tree, let level = place.level(in: tree), let task = tree.task(level) {
                VStack(spacing: Spacing.xxs) {
                    SidebarBackButton(task.title) {
                        withAnimation(Motion.standard) { place.up(from: level, in: tree) }
                    }
                    SubtaskList(tasks: tree.subtasks(of: level), tree: tree) { deleting = $0 }
                }
                .id(level)
                .transition(.sidebarLevel(from: .trailing))
            } else if let spaces = board.spaces {
                SpaceList(spaces: spaces) { deleting = $0 }
                    .transition(.sidebarLevel(from: .leading))
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .confirmation(deleting?.confirmation, subject: $deleting) { deletion in
            Task { await deletion.perform(in: board, navigation: place) }
        }
    }
}

extension AnyTransition {
    /// sidebarLevel slides a level of the sidebar in and out by edge, as a page pushed and popped.
    fileprivate static func sidebarLevel(from edge: Edge) -> AnyTransition {
        .move(edge: edge).combined(with: .opacity)
    }
}

/// deleteAction is the swipe that deletes a row of the sidebar.
private func deleteAction(tint: Color, _ perform: @escaping @MainActor () -> Void) -> TableListAction {
    TableListAction(
        id: "delete", title: String(localized: "Delete", bundle: #bundle), symbol: .trash, tint: tint,
        isDestructive: true, perform: perform)
}

/// ListMove is what a drag in a list of the sidebar asks the service: a row to place right before
/// another, or last.
struct ListMove: Equatable {
    let id: String
    /// before is the row it comes before, nil for the last place.
    let before: String?

    /// The drag of the row at offsets to destination, both among ids as they stood; nil when it leaves
    /// the rows as they are, or drags none of them.
    init?(_ offsets: IndexSet, to destination: Int, in ids: [String]) {
        guard let from = offsets.first, ids.indices.contains(from), destination != from, destination != from + 1
        else { return nil }
        id = ids[from]
        before = ids.indices.contains(destination) ? ids[destination] : nil
    }
}

/// SpaceList lists the spaces, reordered by dragging, then the line that adds one.
private struct SpaceList: View {
    let spaces: [Hubloo_V1_Space]
    let delete: (TaskDeletion) -> Void
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(SettingsModel.self) private var settings
    @Environment(\.theme) private var theme

    /// addID is the row that adds a space, whose shape no block has.
    private static let addID = "+"
    private static let addShape = -1

    var body: some View {
        let items = spaces.map { TableListItem(id: $0.id, shape: $0.taskCount > 0 ? 2 : 1) }
        TableList(
            items + [TableListItem(id: Self.addID, shape: Self.addShape)], onMove: move, swipeActions: swipeActions
        ) { id in
            if id == Self.addID {
                SidebarAddRow(String(localized: "New space", bundle: #bundle)) {
                    Task { await NewWork.space(in: store.tasks, navigation: navigation.tasks) }
                }
            } else {
                SpaceRow(id: id, delete: delete)
                    .environment(store)
                    .environment(navigation)
                    .animationsFollowing(settings)
            }
        }
    }

    private func move(_ offsets: IndexSet, _ destination: Int) {
        guard let move = ListMove(offsets, to: destination, in: spaces.map(\.id)) else { return }
        let board = store.tasks
        navigation.tasks.sendOrder { try await board.placeSpace(move.id, before: move.before) }
    }

    private func swipeActions(_ id: String) -> [TableListAction] {
        guard let space = spaces.first(where: { $0.id == id }) else { return [] }
        return [deleteAction(tint: theme.danger) { delete(TaskDeletion(space)) }]
    }
}

/// SpaceRow is the block of a space, which follows the board: a click shows its tasks.
private struct SpaceRow: View {
    let id: String
    let delete: (TaskDeletion) -> Void
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation

    var body: some View {
        if let space = store.tasks.spaces?.first(where: { $0.id == id }) {
            let place = navigation.tasks
            TimelineView(.everyMinute) { context in
                WorkBlock(
                    TaskPresentation.summary(of: space, now: context.date),
                    isSelected: place.spaceID == id && place.place == .board)
            }
            .onTapGesture { place.openSpace(id) }
            .contextMenu { DeleteButton { delete(TaskDeletion(space)) } }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { place.openSpace(id) }
        }
    }
}

/// SubtaskList lists the sub-tasks of a task, reordered by dragging.
private struct SubtaskList: View {
    let tasks: [Hubloo_V1_Task]
    let tree: TaskTree
    let delete: (TaskDeletion) -> Void
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(SettingsModel.self) private var settings
    @Environment(\.theme) private var theme

    var body: some View {
        TableList(tasks.map { TableListItem(id: $0.id) }, onMove: move, swipeActions: swipeActions) { id in
            SubtaskRow(id: id, delete: delete)
                .environment(store)
                .environment(navigation)
                .animationsFollowing(settings)
        }
    }

    private func move(_ offsets: IndexSet, _ destination: Int) {
        guard let move = ListMove(offsets, to: destination, in: tasks.map(\.id)) else { return }
        let board = store.tasks
        navigation.tasks.sendOrder { try await board.placeTask(move.id, before: move.before) }
    }

    private func swipeActions(_ id: String) -> [TableListAction] {
        guard let task = tree.task(id) else { return [] }
        return [deleteAction(tint: theme.danger) { delete(TaskDeletion(task, in: tree)) }]
    }
}

/// SubtaskRow is the block of a task, which follows the board: a click opens its page, and its own
/// sub-tasks when it has some.
private struct SubtaskRow: View {
    let id: String
    let delete: (TaskDeletion) -> Void
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation

    var body: some View {
        let place = navigation.tasks
        if let tree = place.spaceID.flatMap(store.tasks.tree), let task = tree.task(id) {
            TimelineView(.everyMinute) { context in
                WorkBlock(
                    TaskPresentation.summary(of: task, in: tree, now: context.date),
                    isSelected: place.place.taskID == id)
            }
            .onTapGesture { open() }
            .contextMenu { DeleteButton { delete(TaskDeletion(task, in: tree)) } }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }
        }
    }

    private func open() {
        withAnimation(Motion.standard) { navigation.tasks.open(id, remembering: false) }
    }
}

/// DeleteButton is the entry of a context menu that deletes.
struct DeleteButton: View {
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            Label(String(localized: "Delete", bundle: #bundle), systemImage: Symbol.trash.rawValue)
        }
    }
}
