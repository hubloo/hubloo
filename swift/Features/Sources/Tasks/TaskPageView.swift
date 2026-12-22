import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// TaskPageView is the page of a task: its path, its title and what is done with it, its properties,
/// then its sections. Everything is edited where it stands; a file dropped anywhere joins its
/// artefacts. A task that touches no folder is asked for them before a chat or an execution opens
/// (FolderGate).
struct TaskPageView: View {
    let task: Hubloo_V1_Task
    let space: Hubloo_V1_Space
    let tree: TaskTree
    /// builder makes the settings the sessions of an execution start with.
    let builder: SessionSettingsBuilder
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(SettingsModel.self) private var settings
    @State private var deleting: TaskDeletion?
    @State private var files = ArtefactFiles()
    @State private var gate = FolderGate()

    var body: some View {
        let (board, place) = (store.tasks, navigation.tasks)
        let page = board.page(of: task.id)
        VStack(spacing: 0) {
            PageHeader { TaskPath(task: task, space: space, tree: tree) }
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        PageTitleRow {
                            EditableText(
                                task.title, placeholder: task.title, role: .title,
                                startsEditing: place.namedID == task.id, onEnd: { place.endNaming() },
                                onCommit: { title in
                                    guard !title.isEmpty else { return }
                                    try await update { $0.title = title }
                                })
                            TaskActionBar(task: task, tree: tree, builder: builder, work: work) {
                                deleting = TaskDeletion(task, in: tree)
                            }
                        }
                        TaskProperties(task: task, tree: tree)
                    }
                    BlockersSection(task: task, tree: tree)
                    PageSection(String(localized: "Description", bundle: #bundle)) {
                        EditableText(
                            task.description_p, placeholder: String(localized: "Add a description…", bundle: #bundle)
                        ) { text in try await update { $0.description_p = text } }
                    }
                    IntentionSection(task: task, work: work)
                    CriteriaSection(task: task, artefacts: page?.artefacts ?? [], files: files)
                    SubtasksSection(task: task, tree: tree) { deleting = TaskDeletion($0, in: tree) }
                    if let page {
                        ArtefactsSection(taskID: task.id, artefacts: page.artefacts, files: files)
                    }
                    PullRequestsSection(taskID: task.id, tree: tree)
                    if let page {
                        CommentsSection(taskID: task.id, comments: page.comments)
                    }
                }
                .padding(.horizontal, Spacing.chatSide)
                .padding(.top, Spacing.xxs)
                .padding(.bottom, Spacing.xl)
                .animation(Motion.standard, value: PageLayout(task: task, tree: tree, page: page))
            }
        }
        .modifier(ArtefactDrop(taskID: task.id, files: files))
        .confirmation(deleting?.confirmation, subject: $deleting) { deletion in
            Task { await deletion.perform(in: board, navigation: place) }
        }
        .sheet(
            item: $gate.question, onDismiss: { gate.closed(desk: desk) },
            content: { FolderSheet(question: $0, gate: gate) })
    }

    private var desk: FolderDesk { FolderDesk(store: store, settings: settings, place: navigation.tasks) }

    /// work runs next once the task has folders to work in.
    private func work(_ next: @escaping @MainActor () -> Void) {
        gate.pass(task, in: tree, desk: desk, then: next)
    }

    private func update(_ change: (inout Hubloo_V1_UpdateTaskRequest) -> Void) async throws {
        try await store.tasks.updateTask(task.id, change)
    }
}

/// PageLayout is what the page of a task lays out, without its texts: as one comes, goes or moves, what is
/// around it makes room.
private struct PageLayout: Equatable {
    let blockers: [String]
    let criteria: [String]
    let subtasks: [String: Hubloo_V1_TaskStatus]
    let artefacts: [String]
    let comments: [String]
    let status: Hubloo_V1_TaskStatus

    init(task: Hubloo_V1_Task, tree: TaskTree, page: TaskPage?) {
        blockers = Blocker.blockers(of: task.id, in: tree).map(\.id)
        criteria = task.criteria.map(\.id)
        subtasks = Dictionary(tree.subtasks(of: task.id).map { ($0.id, $0.status) }) { $1 }
        artefacts = page?.artefacts.map(\.id) ?? []
        comments = page?.comments.map(\.id) ?? []
        status = task.status
    }
}

/// PageSection is a section of a page: its title, what stands at the other end of its line, and what
/// it holds.
struct PageSection<Accessory: View, Content: View>: View {
    let title: String
    let accessory: Accessory
    let content: Content
    /// open opens the page of the section, nil for a title that opens none.
    private var open: (() -> Void)?

    init(
        _ title: String, @ViewBuilder accessory: () -> Accessory = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                if let open {
                    LinkHeading(title, action: open)
                } else {
                    Text(title).textStyle(.text, tone: .primary, weight: .semibold).accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
                accessory
            }
            .frame(minHeight: Size.iconButton)
            content
        }
    }

    /// opening makes the title of the section open a page of its own, or nothing for nil.
    func opening(_ open: (() -> Void)?) -> Self {
        var section = self
        section.open = open
        return section
    }
}

/// AddLine is the grey line of an empty section, which a click fills.
struct AddLine: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .textStyle(.text, tone: .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// TaskProperties is the line under the title of a task: its status, its folders and what it waits
/// for, each a menu.
struct TaskProperties: View {
    let task: Hubloo_V1_Task
    let tree: TaskTree
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(SettingsModel.self) private var settings

    var body: some View {
        HStack(spacing: Spacing.l) {
            let stage = TaskPresentation.stage(task.status)
            PropertyMenu(stage.title, stage: stage) { close in
                ForEach(Stage.allCases.filter { $0 != stage }, id: \.self) { other in
                    MenuItem(other.title, stage: other) {
                        close()
                        navigation.tasks.sendStatus(TaskPresentation.status(other), of: task.id, to: store.tasks)
                    }
                }
            }
            folders
            waits
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var folders: some View {
        let shown = TaskPresentation.folders(of: task.id, in: tree)
        let desk = FolderDesk(store: store, settings: settings, place: navigation.tasks)
        let choices = FolderChoices(task: task, tree: tree, folders: desk.listed)
        if shown != nil || !choices.all.isEmpty {
            PropertyMenu(
                shown ?? String(localized: "Folder…", bundle: #bundle), symbol: shown == nil ? nil : .folder,
                isEmpty: shown == nil
            ) { close in
                ForEach(choices.all, id: \.path) { folder in
                    MenuItem(folder.name, symbol: .folder, isChecked: choices.isChosen(folder)) {
                        if choices.isSingle { close() }
                        update(String(localized: "The folders could not be changed", bundle: #bundle)) {
                            $0.folders.folders = choices.toggling(folder)
                        }
                    }
                    .disabled(choices.isInherited(folder))
                }
            }
        }
    }

    @ViewBuilder private var waits: some View {
        let waiting = tree.waits(of: task.id)
        let others = task.canWaitForIds.compactMap(tree.task)
        if !waiting.isEmpty || (!others.isEmpty && task.status == .todo) {
            PropertyMenu(
                waiting.isEmpty
                    ? String(localized: "Waits for…", bundle: #bundle)
                    : String(
                        localized: "Waits for \(waiting.map(\.title).joined(separator: ", "))", bundle: #bundle),
                isEmpty: waiting.isEmpty
            ) { _ in
                ForEach(others, id: \.id) { other in
                    let isChosen = task.waitsForIds.contains(other.id)
                    MenuItem(other.title, isChecked: isChosen, stage: TaskPresentation.stage(other.status)) {
                        let chosen = task.waitsForIds.filter { $0 != other.id }
                        update(String(localized: "What the task waits for could not be changed", bundle: #bundle)) {
                            $0.waits.taskIds = isChosen ? chosen : chosen + [other.id]
                        }
                    }
                }
            }
        }
    }

    /// update changes the task, and says message when the change does not go through.
    private func update(_ message: String, _ change: @escaping (inout Hubloo_V1_UpdateTaskRequest) -> Void) {
        navigation.tasks.send(message) { try await store.tasks.updateTask(task.id, change) }
    }
}

/// FolderChoices is what the menu of the folders of a task offers: the folders of the user, and those
/// the task has that left their list. A sub-task that holds none has one folder; any other task has
/// several, those of the tasks under it added on their own.
struct FolderChoices {
    let all: [Hubloo_V1_TaskFolder]
    let isSingle: Bool
    private let own: [Hubloo_V1_TaskFolder]
    private let inherited: Set<String>

    init(task: Hubloo_V1_Task, tree: TaskTree, folders: [Hubloo_V1_TaskFolder]) {
        own = task.folders
        inherited = Set(tree.under(task.id).flatMap(\.folders).map(\.path))
        isSingle = tree.takesOneFolder(task)
        let known = Set(folders.map(\.path))
        all = folders + tree.folders(of: task.id).filter { !known.contains($0.path) }
    }

    /// isInherited says a folder comes from a task under this one, which alone lets go of it.
    func isInherited(_ folder: Hubloo_V1_TaskFolder) -> Bool {
        inherited.contains(folder.path) && !own.contains { $0.path == folder.path }
    }

    /// isChosen says the task touches a folder.
    func isChosen(_ folder: Hubloo_V1_TaskFolder) -> Bool {
        inherited.contains(folder.path) || own.contains { $0.path == folder.path }
    }

    /// toggling are the folders of the task itself once the user picked folder.
    func toggling(_ folder: Hubloo_V1_TaskFolder) -> [Hubloo_V1_TaskFolder] {
        let others = own.filter { $0.path != folder.path }
        if others.count < own.count { return others }
        return isSingle ? [folder] : own + [folder]
    }
}
