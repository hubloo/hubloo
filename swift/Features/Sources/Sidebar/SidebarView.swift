import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// SidebarView is the left column of the window: in the header row, beside the traffic lights, the
/// name of the app and the "+" of a new session, or of a new task, then the switch between the chats
/// and the tasks. For the chats, the switcher of the four views and the view itself; for the tasks, their
/// own list. Each slides in the direction of the switch that brings it. The profile bar ends it.
public struct SidebarView<TaskList: View>: View {
    let onOpenSettings: () -> Void
    let taskList: () -> TaskList
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation
    @Environment(\.isFullScreen) private var isFullScreen
    @State private var model = SidebarModel()

    /// SidebarView opens the settings with onOpenSettings, from the profile bar, and lists the tasks
    /// with tasks.
    public init(onOpenSettings: @escaping () -> Void, @ViewBuilder tasks: @escaping () -> TaskList) {
        self.onOpenSettings = onOpenSettings
        taskList = tasks
    }

    public var body: some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = BodyCount.record(.sidebar)
        @Bindable var navigation = navigation
        @Bindable var tasks = navigation.tasks
        VStack(spacing: Spacing.m) {
            // The header row, centred on the traffic lights: the name of the app beside them, or on
            // the edge of the switcher in full screen, where they hide; the "+" of a new session on
            // the other edge of the switcher.
            HStack(spacing: Spacing.s) {
                // As large as the question of the new session. A label alone: a click on it is the
                // window's, to drag it, and a double click fills the screen.
                Text(verbatim: "Hubloo")
                    .textStyle(.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .allowsHitTesting(false)
                    .accessibilityAddTraits(.isHeader)
                    .layoutMark(.appName)
                Spacer(minLength: 0)
                // The twin of the button of the settings at the bottom of the sidebar.
                SquareIconButton(.plus, help: tasks.isShown ? Self.newTaskHelp : Self.newSessionHelp) {
                    if tasks.isShown {
                        Task { await NewWork.task(in: store.tasks, navigation: tasks) }
                    } else {
                        navigation.startNewSession()
                    }
                }
                .titleBarControl()
                .layoutMark(.newSession)
            }
            .frame(height: Size.profileBlock)
            .padding(.leading, isFullScreen ? 0 : Size.trafficLights - Spacing.sm)
            TextSwitcher(
                [
                    MenuOption(false, title: String(localized: "Chats", bundle: #bundle)),
                    MenuOption(true, title: String(localized: "Tasks", bundle: #bundle)),
                ], selection: $tasks.isShown
            )
            .layoutMark(.viewSwitcher)
            SlidingPages(tasks.isShown) { _, showsTasks in
                showsTasks ? .forward : .backward
            } content: { showsTasks in
                if showsTasks {
                    taskList()
                } else {
                    VStack(spacing: Spacing.m) {
                        ViewSwitcher(selection: $navigation.sidebarMode)
                        SlidingPages(navigation.sidebarMode, slide: SidebarMode.slide) { SidebarPage(mode: $0) }
                            .modifier(LeaveGroupDrop())
                    }
                }
            }
            ProfileBar(
                name: settings.settings.profile.firstName, avatarColor: settings.settings.profile.avatarColor,
                onProfile: onOpenSettings, onSettings: onOpenSettings
            )
        }
        .padding(.top, Size.titleBarInset)
        // The one edge of the column: nothing in it adds a margin of its own.
        .padding(.horizontal, Spacing.sm)
        .padding(.bottom, Spacing.sm)
        // The lists change as the sessions do: what follows them stands apart, so the sidebar itself
        // is not drawn again with them.
        .background { SidebarFollower() }
        .environment(model)
        .onAppear { model.attach(store: store, settings: settings, navigation: navigation) }
        .onDisappear { model.detach() }
    }

    private static var newSessionHelp: String {
        String(localized: "New session (\(AppShortcut.newSession.label))", bundle: #bundle)
    }
    private static var newTaskHelp: String { String(localized: "New task", bundle: #bundle) }
}

extension SidebarView where TaskList == EmptyView {
    /// SidebarView of the chats alone, for the previews and the tests.
    init(onOpenSettings: @escaping () -> Void) {
        self.init(onOpenSettings: onOpenSettings) { EmptyView() }
    }
}

/// SidebarFollower tells the Navigation what the sidebar lists, as the lists change: the sessions
/// ⌘↑ and ⌘↓ step through, a group as one row, and the folder the Folders view keeps open. It draws
/// nothing.
struct SidebarFollower: View {
    @Environment(SidebarModel.self) private var model
    @Environment(Navigation.self) private var navigation

    var body: some View {
        Color.clear
            .onChange(of: visibleSessionIDs, initial: true) { _, ids in
                navigation.visibleSessionIDs = ids
            }
            .onChange(of: keptOpenFolder, initial: true) { _, folder in
                if navigation.openFolder != folder { navigation.openFolder = folder }
            }
    }

    /// keptOpenFolder is the folder the Folders view keeps open: the open one while the list of the
    /// user holds it, whatever its sessions, nil once it is removed.
    private var keptOpenFolder: String? {
        guard model.isLaidOut, let folder = navigation.openFolder else { return navigation.openFolder }
        return model.folderNames[folder] != nil ? folder : nil
    }

    /// visibleSessionIDs are the sessions ⌘↑ and ⌘↓ step through: those listed, or those of En cours
    /// when the view lists none, a group standing for its active chat, which a step opens it on, and an
    /// execution for the chat of its agent that is open, else of the one that drives it.
    private var visibleSessionIDs: [String] {
        if let taskID = model.openExecution(in: navigation.sidebarMode, navigation: navigation) {
            return model.executionRow(SidebarRowID.execution(taskID))?.row.sessionIDs ?? []
        }
        let rows: [TableListItem<String>] =
            switch navigation.sidebarMode {
            case .recents: model.recents
            case .folders where navigation.openFolder != nil:
                model.folderSessions[navigation.openFolder ?? ""] ?? []
            default: model.inProgress
            }
        let agents = rows.map(\.id).map { row in
            guard SidebarRowID.isExecution(row) else { return row }
            let sessionIDs = model.executionRow(row)?.row.sessionIDs ?? []
            return sessionIDs.first { $0 == navigation.selectedSessionID } ?? sessionIDs.first ?? row
        }
        return Self.sessionIDs(of: agents, groups: navigation.groups)
    }

    /// sessionIDs are the sessions rows stand for: a session its own, a group its active chat.
    nonisolated static func sessionIDs(of rows: [String], groups: ChatGroups) -> [String] {
        rows.compactMap { row in
            guard let groupID = SidebarRowID.groupID(of: row) else { return row }
            return groups.group(id: groupID)?.activeSessionID
        }
    }
}

/// SidebarPage is one view of the sidebar, as the switcher names it, drawn from the SidebarModel of
/// the environment.
struct SidebarPage: View {
    let mode: SidebarMode
    @Environment(SidebarModel.self) private var model
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation

    var body: some View {
        switch mode {
        case .inProgress:
            ExecutionLevels(mode: mode) {
                SessionListView(items: model.inProgress, mode: mode, onMove: moveSession, hint: hint(for: mode))
            }
        case .folders:
            ExecutionLevels(mode: mode) { FoldersView() }
        case .recents:
            ExecutionLevels(mode: mode) {
                SessionListView(items: model.recents, mode: mode, hint: hint(for: mode))
            }
        case .search:
            SearchView()
        }
    }

    /// hint is the hint of an empty view, once the views are laid out: an empty list before that
    /// is not yet filled.
    private func hint(for mode: SidebarMode) -> SidebarHint? {
        model.isLaidOut ? SidebarHint.hint(for: mode) : nil
    }

    /// moveSession keeps the order of a drag, a group or an execution moving its sessions together.
    private func moveSession(_ offsets: IndexSet, _ destination: Int) {
        let order = ManualOrdering.moving(
            model.inProgress.map(\.id), fromOffsets: offsets, toOffset: destination,
            order: settings.settings.order.sessions
        ) { row in
            if SidebarRowID.isExecution(row) {
                let agents = model.executionRow(row)?.row.sessionIDs ?? []
                return agents.filter { navigation.groups.group(of: $0) == nil }
            }
            return SidebarRowID.groupID(of: row) == nil ? [row] : model.groupRow(row)?.row.sessionIDs ?? []
        }
        try? settings.update { $0.order.sessions = order }
    }
}

#Preview("Light", traits: .fixedLayout(width: Size.sidebar, height: Size.settingsHeight)) {
    SidebarView {}.previewEnvironment(.light, navigation: Navigation(selection: .session("s1")))
}

#Preview("Dark", traits: .fixedLayout(width: Size.sidebar, height: Size.settingsHeight)) {
    SidebarView {}.previewEnvironment(.dark, navigation: Navigation(selection: .session("s1")))
}
