import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// SpacePage is the board of a space: its name, then its tasks in the column of their status. A
/// card opens its task; dropped on another column, it takes its status.
struct SpacePage: View {
    let space: Hubloo_V1_Space
    let tree: TaskTree
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @State private var deleting: TaskDeletion?
    /// height is the height the page leaves the board.
    @State private var height: CGFloat = 0

    var body: some View {
        let (board, place) = (store.tasks, navigation.tasks)
        VStack(spacing: 0) {
            PageHeader {
                EditableText(
                    space.name, placeholder: space.name, role: .title, startsEditing: place.namedID == space.id,
                    onEnd: { place.endNaming() },
                    onCommit: { name in
                        guard !name.isEmpty else { return }
                        try await board.renameSpace(space.id, name: name)
                    }
                )
                .lineLimit(1)
            } corner: {
                OverflowMenu { close in
                    MenuItem(String(localized: "Delete", bundle: #bundle)) {
                        close()
                        deleting = TaskDeletion(space)
                    }
                }
            }
            if tree.top.isEmpty {
                StartPage(action: String(localized: "New task", bundle: #bundle)) {
                    await NewWork.task(in: board, navigation: place)
                }
            } else {
                ScrollView {
                    // Down to the bottom of the page, so a card drops anywhere in a column.
                    TaskColumns(
                        tasks: tree.top, stages: Stage.allCases, showsCounts: true,
                        minHeight: max(height - Spacing.l - Spacing.xl, Size.boardColumn)
                    ) { task in
                        TimelineView(.everyMinute) { context in
                            BoardCard(
                                title: task.title, detail: task.description_p,
                                lines: TaskPresentation.lines(of: task.id, in: tree),
                                age: Format.age(of: task.updateTime.date, now: context.date))
                        }
                    } open: {
                        place.open($0.id)
                    } delete: {
                        deleting = TaskDeletion($0, in: tree)
                    }
                    .padding(.horizontal, Spacing.chatSide)
                    .padding(.top, Spacing.l)
                    .padding(.bottom, Spacing.xl)
                }
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    height = $0
                }
            }
        }
        .confirmation(deleting?.confirmation, subject: $deleting) { deletion in
            Task { await deletion.perform(in: board, navigation: place) }
        }
    }
}

/// TaskColumns is a board: a column per stage, each with its tasks in their order. A click on a card
/// opens it; dropped on another column, it takes its status. A card whose status changes glides to its
/// column. The columns share the width, down to the one they need, past which the board scrolls.
struct TaskColumns<Card: View, Lead: View>: View {
    let tasks: [Hubloo_V1_Task]
    let stages: [Stage]
    let showsCounts: Bool
    let minHeight: CGFloat
    let card: (Hubloo_V1_Task) -> Card
    let lead: Lead
    let open: (Hubloo_V1_Task) -> Void
    let delete: (Hubloo_V1_Task) -> Void
    @State private var width: CGFloat = 0
    @Namespace private var namespace

    /// The board of tasks in the columns of stages, each minHeight high at least; card draws a task,
    /// lead stands above the cards of the first column, open opens a card, and delete asks to delete a
    /// task.
    init(
        tasks: [Hubloo_V1_Task], stages: [Stage], showsCounts: Bool = false, minHeight: CGFloat = Size.boardColumn,
        @ViewBuilder card: @escaping (Hubloo_V1_Task) -> Card, @ViewBuilder lead: () -> Lead = { EmptyView() },
        open: @escaping (Hubloo_V1_Task) -> Void, delete: @escaping (Hubloo_V1_Task) -> Void
    ) {
        self.open = open
        self.tasks = tasks
        self.stages = stages
        self.showsCounts = showsCounts
        self.minHeight = minHeight
        self.card = card
        self.lead = lead()
        self.delete = delete
    }

    var body: some View {
        let needed = CGFloat(stages.count) * (Size.boardColumnMinimum + Spacing.m) - Spacing.m
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: Spacing.m) {
                ForEach(stages, id: \.self) { stage in
                    TaskColumn(
                        stage: stage, tasks: tasks.filter { TaskPresentation.stage($0.status) == stage },
                        showsCount: showsCounts, minHeight: minHeight, namespace: namespace, card: card, open: open,
                        delete: delete
                    ) {
                        if stage == stages.first { lead }
                    }
                }
            }
            // Every column is as tall as the tallest, so a card drops anywhere under a short one.
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: max(width, needed))
            .animation(Motion.standard, value: tasks.map { CardPlace(id: $0.id, status: $0.status) })
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        // A board that scrolls runs to the edges of the page, and the fill of a column hovered around it.
        .scrollClipDisabled()
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
    }
}

/// CardPlace is where the card of a task stands on a board.
private struct CardPlace: Equatable {
    let id: String
    let status: Hubloo_V1_TaskStatus
}

/// TaskColumn is the column of a stage.
private struct TaskColumn<Card: View, Lead: View>: View {
    let stage: Stage
    let tasks: [Hubloo_V1_Task]
    let showsCount: Bool
    let minHeight: CGFloat
    let namespace: Namespace.ID
    let card: (Hubloo_V1_Task) -> Card
    let open: (Hubloo_V1_Task) -> Void
    let delete: (Hubloo_V1_Task) -> Void
    @ViewBuilder let lead: Lead
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(\.theme) private var theme
    @State private var isTargeted = false

    var body: some View {
        let place = navigation.tasks
        VStack(alignment: .leading, spacing: Spacing.s) {
            BoardColumnTitle(stage, count: showsCount ? tasks.count : nil)
                .padding(.bottom, Spacing.xxs)
            lead
            ForEach(tasks, id: \.id) { task in
                card(task)
                    .matchedGeometryEffect(id: task.id, in: namespace)
                    .onTapGesture { open(task) }
                    .onDrag {
                        place.draggedTaskID = task.id
                        return TaskDrag.provider(for: task.id)
                    }
                    .contextMenu { DeleteButton { delete(task) } }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { open(task) }
            }
        }
        .frame(maxWidth: .infinity, minHeight: minHeight, maxHeight: .infinity, alignment: .topLeading)
        .background {
            // Past the column on every side, so its cards stand inside it.
            if isTargeted {
                RoundedRectangle(cornerRadius: Radius.card).fill(theme.hoverFill).padding(-Spacing.xxs)
            }
        }
        .contentShape(.rect)
        .onDrop(
            of: [TaskDrag.type],
            delegate: TaskDropDelegate(held: tasks.map(\.id), place: place, isTargeted: $isTargeted) { id in
                let status = TaskPresentation.status(stage)
                place.sendStatus(status, of: id, to: store.tasks)
            })
    }
}

/// TaskDropDelegate takes the card of a task dragged onto a column from another one.
@MainActor
private struct TaskDropDelegate: DropDelegate {
    /// held are the tasks of the column.
    let held: [String]
    let place: TaskNavigation
    @Binding var isTargeted: Bool
    let take: (String) -> Void

    /// taken is the task dragged, nil when the column holds it already.
    private var taken: String? {
        place.draggedTaskID.flatMap { held.contains($0) ? nil : $0 }
    }

    func validateDrop(info: DropInfo) -> Bool { taken != nil }

    func dropEntered(info: DropInfo) { isTargeted = true }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func dropExited(info: DropInfo) { isTargeted = false }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard let taken else { return false }
        place.draggedTaskID = nil
        take(taken)
        return true
    }
}
