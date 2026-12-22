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

    var body: some View {
        let (board, place) = (store.tasks, navigation.tasks)
        VStack(spacing: 0) {
            PageHeader {
                EditableText(
                    space.name, placeholder: space.name, role: .title, startsEditing: place.namedID == space.id,
                    onEnd: { place.endNaming() },
                    onCommit: { name in
                        guard !name.isEmpty else { return }
                        Task { try? await board.renameSpace(space.id, name: name) }
                    })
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
                    TaskColumns(tasks: tree.top, stages: Stage.allCases, showsCounts: true) { task in
                        TimelineView(.everyMinute) { context in
                            BoardCard(
                                title: task.title, detail: task.description_p,
                                lines: TaskPresentation.lines(of: task.id, in: tree),
                                age: Format.age(of: task.updateTime.date, now: context.date))
                        }
                    } delete: {
                        deleting = TaskDeletion($0, in: tree)
                    }
                    .padding(.horizontal, Spacing.chatSide)
                    .padding(.vertical, Spacing.s)
                    .padding(.bottom, Spacing.xl)
                }
            }
        }
        .confirmation(deleting?.confirmation, subject: $deleting) { deletion in
            Task { await deletion.perform(in: board, navigation: place) }
        }
    }
}

/// TaskColumns is a board: a column per stage, each with its tasks in their order. A card opens its
/// task; dropped on another column, it takes its status. The columns share the width, down to the
/// one they need, past which the board scrolls.
struct TaskColumns<Card: View, Lead: View>: View {
    let tasks: [Hubloo_V1_Task]
    let stages: [Stage]
    let showsCounts: Bool
    let card: (Hubloo_V1_Task) -> Card
    let lead: Lead
    let delete: (Hubloo_V1_Task) -> Void
    /// dragged is the task whose card the user drags, which a column hovered takes.
    @State private var dragged: String?
    @State private var width: CGFloat = 0

    /// The board of tasks in the columns of stages; card draws a task, lead stands above the cards of
    /// the first column, and delete asks to delete a task.
    init(
        tasks: [Hubloo_V1_Task], stages: [Stage], showsCounts: Bool = false,
        @ViewBuilder card: @escaping (Hubloo_V1_Task) -> Card, @ViewBuilder lead: () -> Lead = { EmptyView() },
        delete: @escaping (Hubloo_V1_Task) -> Void
    ) {
        self.tasks = tasks
        self.stages = stages
        self.showsCounts = showsCounts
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
                        showsCount: showsCounts, dragged: $dragged, card: card, delete: delete
                    ) {
                        if stage == stages.first { lead }
                    }
                }
            }
            // Every column is as tall as the tallest, so a card drops anywhere under a short one.
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: max(width, needed))
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
    }
}

/// TaskColumn is the column of a stage.
private struct TaskColumn<Card: View, Lead: View>: View {
    let stage: Stage
    let tasks: [Hubloo_V1_Task]
    let showsCount: Bool
    @Binding var dragged: String?
    let card: (Hubloo_V1_Task) -> Card
    let delete: (Hubloo_V1_Task) -> Void
    @ViewBuilder let lead: Lead
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(\.theme) private var theme
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            BoardColumnTitle(stage, count: showsCount ? tasks.count : nil)
                .padding(.bottom, Spacing.xxs)
            lead
            ForEach(tasks, id: \.id) { task in
                card(task)
                    .onTapGesture { navigation.tasks.open(task.id) }
                    .onDrag {
                        dragged = task.id
                        return TaskDrag.provider(for: task.id)
                    }
                    .contextMenu { DeleteButton { delete(task) } }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { navigation.tasks.open(task.id) }
            }
        }
        .frame(maxWidth: .infinity, minHeight: Size.boardColumn, maxHeight: .infinity, alignment: .topLeading)
        .background {
            // Past the column on every side, so its cards stand inside it.
            if isTargeted, takesDrop {
                RoundedRectangle(cornerRadius: Radius.card).fill(theme.hoverFill).padding(-Spacing.xxs)
            }
        }
        .contentShape(.rect)
        .onDrop(of: [TaskDrag.type], isTargeted: $isTargeted) { _ in
            guard takesDrop, let id = dragged else { return false }
            dragged = nil
            let status = TaskPresentation.status(stage)
            Task { try? await store.tasks.updateTask(id) { $0.status = status } }
            return true
        }
    }

    /// takesDrop says the card dragged comes from another column.
    private var takesDrop: Bool {
        dragged.map { id in !tasks.contains { $0.id == id } } ?? false
    }
}
