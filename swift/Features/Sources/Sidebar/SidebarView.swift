import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// SidebarView is the left column of the window: the small "+" of a new session on the line of the
/// traffic lights, the switcher of the four views, the view itself, which slides in the direction of
/// the switch, and the profile bar.
public struct SidebarView: View {
    let onOpenSettings: () -> Void
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation
    @State private var shownMode: SidebarMode?
    @State private var slide = SidebarSlide.forward

    /// SidebarView opens the settings with onOpenSettings, from the profile bar.
    public init(onOpenSettings: @escaping () -> Void) {
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        @Bindable var navigation = navigation
        VStack(spacing: Spacing.m) {
            HStack {
                Spacer()
                PlainIconButton(.plus, help: "\(AppShortcut.newSession.title) (\(AppShortcut.newSession.label))") {
                    navigation.startNewSession()
                }
            }
            .frame(height: Size.titleBar)
            ViewSwitcher(selection: $navigation.sidebarMode)
                .padding(.horizontal, Spacing.xxxs)
            ZStack(alignment: .top) {
                content(shownMode ?? navigation.sidebarMode)
                    .id(shownMode ?? navigation.sidebarMode)
                    .transition(slide.transition)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .clipped()
            ProfileBar(
                name: settings.settings.profile.firstName, avatar: MascotStyle(profile: settings.settings.profile),
                onProfile: onOpenSettings, onSettings: onOpenSettings
            )
            // On the edge of the switcher above it.
            .padding(.horizontal, Spacing.xxxs)
        }
        .padding(.top, Spacing.m)
        .padding(.horizontal, Spacing.sm)
        .padding(.bottom, Spacing.sm)
        .onChange(of: navigation.sidebarMode, initial: true) { _, mode in
            guard let shown = shownMode, shown != mode else {
                shownMode = mode
                return
            }
            // The view leaving keeps the transition it was last drawn with: it takes the new slide
            // in this update, and the switch waits for the next one.
            slide = SidebarSlide.between(shown, mode)
            Task { @MainActor in
                withAnimation(Motion.standard) { shownMode = mode }
            }
        }
        .onChange(of: visibleSessionIDs, initial: true) { _, ids in
            navigation.visibleSessionIDs = ids
        }
        .onChange(of: keptOpenProject, initial: true) { _, project in
            if navigation.openProject != project { navigation.openProject = project }
        }
    }

    @ViewBuilder private func content(_ mode: SidebarMode) -> some View {
        switch mode {
        case .inProgress:
            SessionListView(
                sessions: SidebarLists.inProgress(store.sessions(), order: settings.settings.order),
                onMove: moveSession, hint: SidebarHint.hint(for: .inProgress))
        case .projects:
            ProjectsView()
        case .recents:
            SessionListView(sessions: SidebarLists.recents(store.sessions()), hint: SidebarHint.hint(for: .recents))
        case .search:
            SearchView()
        }
    }

    private var keptOpenProject: String? {
        let sessions = store.sessions()
        return SidebarLists.openProject(
            navigation.openProject, in: sessions, lookup: ProjectLookup(store: store, sessions: sessions))
    }

    private var visibleSessionIDs: [String] {
        let sessions = store.sessions()
        return SidebarLists.visibleSessionIDs(
            mode: navigation.sidebarMode, openProject: navigation.openProject, sessions: sessions,
            order: settings.settings.order, lookup: ProjectLookup(store: store, sessions: sessions))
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
