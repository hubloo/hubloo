import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// TaskColumns is a board: a column per stage, each with its tasks in the order of the user. A click on a
/// card opens it. A card dragged makes the others move apart where it would fall; dropped there, it takes
/// the place, and the status of the column when it is another. A card whose status changes glides to its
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
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(SettingsModel.self) private var settings
    @State private var width: CGFloat = 0
    @State private var drag = CardDrag()
    @Namespace private var namespace

    /// The board of tasks, those of one parent as the service lists them, in the columns of stages, each
    /// minHeight high at least; card draws a task, lead stands above the cards of the first column, open
    /// opens a card, and delete asks to delete a task.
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
        let (board, place) = (store.tasks, navigation.tasks)
        let boardWidth = max(width, CGFloat(stages.count) * (Size.boardColumnMinimum + Spacing.m) - Spacing.m)
        let cards = BoardCards(tasks, by: settings.settings.order.tasks)
        let columns = stages.map { stage in
            Column(stage: stage, tasks: cards.column(stage, moving: drag.taskID, to: drag.slot))
        }
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: Spacing.m) {
                ForEach(columns, id: \.stage) { column in
                    TaskColumn(
                        stage: column.stage, tasks: column.tasks,
                        count: showsCounts ? cards.column(column.stage).count : nil, minHeight: minHeight, drag: drag,
                        namespace: namespace, card: card, open: open, delete: delete
                    ) {
                        if column.stage == stages.first { lead }
                    }
                }
            }
            // Every column is as tall as the tallest, so a card drops anywhere under a short one.
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: boardWidth)
            .animation(Motion.standard, value: columns.map { $0.tasks.map(\.id) })
            .scrolled(by: drag.scroller)
            .contentShape(.rect)
            .onDrop(
                of: [TaskDrag.type],
                delegate: CardDropDelegate(
                    drag: drag, cards: cards, stages: stages, width: boardWidth, place: place
                ) { id, slot in
                    place.dropCard(id, in: slot, among: cards, on: board, settings: settings)
                })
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

    /// Column is what a column shows.
    private struct Column {
        let stage: Stage
        let tasks: [Hubloo_V1_Task]
    }
}

/// TaskColumn is the column of a stage.
private struct TaskColumn<Card: View, Lead: View>: View {
    let stage: Stage
    /// tasks are those whose cards it shows, the one dragged where it would fall.
    let tasks: [Hubloo_V1_Task]
    /// count is how many tasks have the status of the column, nil to show none.
    let count: Int?
    let minHeight: CGFloat
    let drag: CardDrag
    let namespace: Namespace.ID
    let card: (Hubloo_V1_Task) -> Card
    let open: (Hubloo_V1_Task) -> Void
    let delete: (Hubloo_V1_Task) -> Void
    @ViewBuilder let lead: Lead
    @Environment(Navigation.self) private var navigation
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            VStack(alignment: .leading, spacing: Spacing.s) {
                BoardColumnTitle(stage, count: count).padding(.bottom, Spacing.xxs)
                lead
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                drag.titles[stage] = $0
            }
            ForEach(tasks, id: \.id) { task in
                card(task)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        drag.heights[task.id] = $0
                    }
                    .matchedGeometryEffect(id: task.id, in: namespace)
                    // The card dragged is under the pointer: where it would fall, it leaves its room empty.
                    .opacity(task.id == drag.taskID ? 0 : 1)
                    .onTapGesture { open(task) }
                    .onDrag {
                        navigation.tasks.draggedTaskID = task.id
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
            if drag.slot?.stage == stage {
                RoundedRectangle(cornerRadius: Radius.card).fill(theme.hoverFill).padding(-Spacing.xxs)
            }
        }
    }
}
