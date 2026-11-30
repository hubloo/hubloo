import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// SidebarView is the left column of the window: the small "+" of a new session on the line of the
/// traffic lights, the switcher of the four views, the view itself, and the profile bar.
public struct SidebarView: View {
    let onOpenSettings: () -> Void
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation

    /// SidebarView opens the settings with onOpenSettings, from the profile bar.
    public init(onOpenSettings: @escaping () -> Void) {
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        @Bindable var navigation = navigation
        VStack(spacing: Spacing.m) {
            HStack {
                Spacer()
                PlainIconButton(.plus, help: "Nouvelle session (⌘N)") {
                    navigation.startNewSession()
                }
            }
            .frame(height: Size.titleBar)
            ViewSwitcher(selection: $navigation.sidebarMode)
                .padding(.horizontal, Spacing.xxxs)
            content
                .frame(maxHeight: .infinity, alignment: .top)
            ProfileBar(
                name: settings.settings.profile.firstName, avatar: MascotStyle(profile: settings.settings.profile),
                onProfile: onOpenSettings, onSettings: onOpenSettings)
        }
        .padding(.top, Spacing.m)
        .padding(.horizontal, Spacing.sm)
        .padding(.bottom, Spacing.sm)
        .onChange(of: visibleSessionIDs, initial: true) { _, ids in
            navigation.visibleSessionIDs = ids
        }
        .onChange(of: keptOpenProject, initial: true) { _, project in
            if navigation.openProject != project { navigation.openProject = project }
        }
    }

    @ViewBuilder private var content: some View {
        switch navigation.sidebarMode {
        case .inProgress:
            SessionListView(
                sessions: SidebarLists.inProgress(store.sessions(), order: settings.settings.order),
                onMove: moveSession)
        case .projects:
            ProjectsView()
        case .recents:
            SessionListView(sessions: SidebarLists.recents(store.sessions()))
        case .search:
            SearchView()
        }
    }

    private var keptOpenProject: String? {
        SidebarLists.openProject(navigation.openProject, in: store.sessions())
    }

    private var visibleSessionIDs: [String] {
        SidebarLists.visibleSessionIDs(
            mode: navigation.sidebarMode, openProject: navigation.openProject, sessions: store.sessions(),
            order: settings.settings.order)
    }

    private func moveSession(_ offsets: IndexSet, _ destination: Int) {
        let displayed = SidebarLists.inProgress(store.sessions(), order: settings.settings.order).map(\.id)
        let order = ManualOrdering.moving(
            displayed, fromOffsets: offsets, toOffset: destination, order: settings.settings.order.sessions)
        try? settings.update { $0.order.sessions = order }
    }
}

#Preview("Light", traits: .fixedLayout(width: Size.sidebar, height: Size.settingsHeight)) {
    SidebarView {}.previewEnvironment(.light, navigation: Navigation(selection: .session("s1")))
}

#Preview("Dark", traits: .fixedLayout(width: Size.sidebar, height: Size.settingsHeight)) {
    SidebarView {}.previewEnvironment(.dark, navigation: Navigation(selection: .session("s1")))
}
