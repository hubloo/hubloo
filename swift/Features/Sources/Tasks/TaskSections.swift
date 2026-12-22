import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// CriteriaSection lists the criteria of a task, each ticked and rewritten where it stands, removed
/// once emptied, the artefact that proves it after its text, then the line that adds one after the
/// other.
struct CriteriaSection: View {
    let task: Hubloo_V1_Task
    /// artefacts are those the task sees, among which the proofs of its criteria.
    let artefacts: [Hubloo_V1_Artefact]
    let files: ArtefactFiles
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation

    var body: some View {
        PageSection(String(localized: "Acceptance criteria", bundle: #bundle)) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                ForEach(task.criteria, id: \.id, content: row)
                EditableText(
                    "", placeholder: String(localized: "Add a criterion…", bundle: #bundle), keepsEditing: true
                ) { text in try await store.tasks.addCriterion(text, to: task.id) }
                // Under the text of the criteria, past their boxes.
                .padding(.leading, task.criteria.isEmpty ? 0 : IconSize.medium.slot + Spacing.xxs)
            }
        }
    }

    private func row(_ criterion: Hubloo_V1_TaskCriterion) -> some View {
        let proof = TaskPresentation.proof(of: criterion, among: artefacts)
        return HStack(alignment: .firstTextBaseline, spacing: Spacing.xxs) {
            CriterionBox(isDone: criterion.done) {
                navigation.tasks.send(String(localized: "The criterion could not be changed", bundle: #bundle)) {
                    try await store.tasks.updateCriterion(criterion.id, of: task.id, done: !criterion.done)
                }
            }
            EditableText(criterion.text, placeholder: criterion.text, fillsWidth: proof == nil) { text in
                if text.isEmpty {
                    try await store.tasks.deleteCriterion(criterion.id, of: task.id)
                } else {
                    try await store.tasks.updateCriterion(criterion.id, of: task.id, text: text)
                }
            }
            if let proof {
                ProofChip(artefact: proof, among: artefacts, files: files)
                    .padding(.leading, Spacing.xxs)
            }
        }
    }
}

/// CriterionBox is the box of a criterion, which a click ticks, a step darker under the pointer.
private struct CriterionBox: View {
    let isDone: Bool
    let toggle: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: toggle) {
            // On the edge of the page, as the titles.
            Image(isDone ? .taskDone : .taskPending)
                .iconSize(.medium)
                .frame(width: IconSize.medium.slot, alignment: .leading)
                .foregroundStyle(color)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .tracksHover($isHovered)
        .accessibilityLabel(LocalizedStringResource("Met", bundle: #bundle))
        .accessibilityAddTraits(isDone ? .isSelected : [])
    }

    private var color: Color {
        if isDone { return isHovered ? theme.addition : theme.success }
        return isHovered ? theme.textPrimary : theme.textSecondary
    }
}

/// SubtasksSection shows the sub-tasks of a task as a board, or as the graph of what waits for what,
/// and names a new one in its card.
struct SubtasksSection: View {
    let task: Hubloo_V1_Task
    let tree: TaskTree
    let delete: (Hubloo_V1_Task) -> Void
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(\.theme) private var theme
    @AppStorage(TaskNavigation.graphKey) private var showsGraph = false
    @State private var isNaming = false

    var body: some View {
        let subtasks = tree.subtasks(of: task.id)
        PageSection(String(localized: "Sub-tasks", bundle: #bundle)) {
            if !subtasks.isEmpty {
                SymbolSwitcher(
                    [
                        SymbolOption(false, symbol: .columns, help: String(localized: "Board", bundle: #bundle)),
                        SymbolOption(true, symbol: .branch, help: String(localized: "Graph", bundle: #bundle)),
                    ], selection: $showsGraph)
            }
            PlainIconButton(.plus, help: String(localized: "New sub-task", bundle: #bundle), action: add)
        } content: {
            if subtasks.isEmpty, !isNaming {
                AddLine(title: String(localized: "Add a sub-task…", bundle: #bundle), action: add)
            } else {
                // In the order of the switcher.
                ArrivingPages(showsGraph) { _, showsGraph in
                    showsGraph ? .forward : .backward
                } content: { showsGraph in
                    if showsGraph { graph(of: subtasks) } else { board(of: subtasks) }
                }
            }
        }
    }

    private func graph(of subtasks: [Hubloo_V1_Task]) -> some View {
        let graph = TaskGraph(of: task.id, in: tree)
        return LinkGraph(nodes: graph.nodes, links: graph.links) { id in
            if let subtask = subtasks.first(where: { $0.id == id }) {
                navigation.openWork(on: subtask)
            } else {
                navigation.tasks.open(id)
            }
        }
    }

    private func board(of subtasks: [Hubloo_V1_Task]) -> some View {
        TaskColumns(tasks: subtasks, stages: stages(of: subtasks)) { subtask in
            BoardCard(
                title: subtask.title, detail: subtask.description_p,
                lines: TaskPresentation.folders(of: subtask.id, in: tree).map { [MetaLine(.folder, $0)] } ?? [])
        } lead: {
            if isNaming { namingCard }
        } open: {
            navigation.openWork(on: $0)
        } delete: {
            delete($0)
        }
    }

    /// stages are the columns: the one of what waits to be reviewed shows once a sub-task does.
    private func stages(of subtasks: [Hubloo_V1_Task]) -> [Stage] {
        Stage.allCases.filter { stage in stage != .review || subtasks.contains { $0.status == .review } }
    }

    private var namingCard: some View {
        EditableText(
            "", placeholder: String(localized: "New sub-task", bundle: #bundle), role: .name, startsEditing: true,
            onEnd: { isNaming = false },
            onCommit: { title in
                _ = try await store.tasks.createTask(title: title, in: task.spaceID, parentID: task.id)
            }
        )
        .padding(Spacing.m)
        .background(theme.surfaceSecondary, in: .rect(cornerRadius: Radius.well))
    }

    private func add() {
        showsGraph = false
        isNaming = true
    }
}

/// CommentsSection lists the comments of a task, the oldest first, then the field that adds one.
struct CommentsSection: View {
    let taskID: String
    let comments: [Hubloo_V1_TaskComment]
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation

    var body: some View {
        let place = navigation.tasks
        PageSection(String(localized: "Comments", bundle: #bundle)) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                ForEach(comments, id: \.id) { comment in
                    if comment.id != comments.first?.id { Divider() }
                    row(comment)
                }
                InputField(
                    String(localized: "Comment…", bundle: #bundle),
                    text: Binding(
                        get: { place.commentTexts[taskID] ?? "" }, set: { place.commentTexts[taskID] = $0 }),
                    style: .onCard
                )
                .onSubmit(send)
            }
        }
    }

    private func row(_ comment: Hubloo_V1_TaskComment) -> some View {
        HStack(alignment: .top, spacing: Spacing.s) {
            let profile = settings.settings.profile
            Avatar(name: profile.firstName, color: profile.avatarColor)
            VStack(alignment: .leading, spacing: Spacing.xxxs) {
                HStack(spacing: Spacing.xs) {
                    Text(profile.firstName).textStyle(.heading)
                    TimelineView(.everyMinute) { context in
                        Text(Format.age(of: comment.createTime.date, now: context.date)).textStyle(.subtitle)
                    }
                }
                Text(comment.text)
                    .textStyle(.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// send adds the comment typed, which comes back in the field when the service refuses it.
    private func send() {
        let place = navigation.tasks
        let text = (place.commentTexts[taskID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        place.commentTexts[taskID] = nil
        Task {
            do {
                try await store.tasks.addComment(text, to: taskID)
            } catch {
                if (place.commentTexts[taskID] ?? "").isEmpty { place.commentTexts[taskID] = text }
            }
        }
    }
}
