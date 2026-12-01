import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// SidebarView is the left column of the window: under the line of the traffic lights, the name of
/// the app and the "+" of a new session, then the switcher of the four views, the view itself, which
/// slides in the direction of the switch, and the profile bar.
public struct SidebarView: View {
    let onOpenSettings: () -> Void
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation
    @State private var pager = SidebarPager()
    @State private var model = SidebarModel()

    /// SidebarView opens the settings with onOpenSettings, from the profile bar.
    public init(onOpenSettings: @escaping () -> Void) {
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = BodyCount.record(.sidebar)
        @Bindable var navigation = navigation
        VStack(spacing: Spacing.m) {
            // The line of the traffic lights, which holds them alone, then the name of the app with
            // the "+" of a new session. The name keeps the room of its line above and below its
            // letters, and the "+" is taller than its line: the gap above the line is the shorter,
            // so the letters stand as far from the traffic lights as from the switcher.
            VStack(spacing: Spacing.xxs) {
                Color.clear
                    .frame(height: Size.titleBar)
                    .accessibilityHidden(true)
                HStack(spacing: Spacing.s) {
                    // As large as the question of the new session, on the edge of the switcher under
                    // it. A label alone: a click on it is the window's, to drag it.
                    Text(verbatim: "Hubloo")
                        .textStyle(.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .allowsHitTesting(false)
                        .accessibilityAddTraits(.isHeader)
                        .layoutMark(.appName)
                    Spacer(minLength: 0)
                    // The twin of the button of the settings at the bottom of the sidebar.
                    SquareIconButton(
                        .plus,
                        help: String(localized: "New session (\(AppShortcut.newSession.label))", bundle: #bundle)
                    ) {
                        navigation.startNewSession()
                    }
                    .layoutMark(.newSession)
                }
                .padding(.horizontal, Spacing.xxxs)
            }
            ViewSwitcher(selection: $navigation.sidebarMode)
                .layoutMark(.viewSwitcher)
                .padding(.horizontal, Spacing.xxxs)
            SidebarPages(mode: navigation.sidebarMode, pager: pager, animation: Motion.standard) {
                SidebarPage(mode: $0)
            }
            ProfileBar(
                name: settings.settings.profile.firstName, avatar: MascotStyle(profile: settings.settings.profile),
                onProfile: onOpenSettings, onSettings: onOpenSettings
            )
            // On the edge of the switcher above it.
            .padding(.horizontal, Spacing.xxxs)
        }
        .padding(.top, Size.titleBarInset)
        .padding(.horizontal, Spacing.sm)
        .padding(.bottom, Spacing.sm)
        // The lists change as the sessions do: what follows them stands apart, so the sidebar itself
        // is not drawn again with them.
        .background { SidebarFollower() }
        .environment(model)
        .onAppear { model.attach(store: store, settings: settings) }
        .onDisappear { model.detach() }
    }
}

/// SidebarFollower tells the Navigation what the sidebar lists, as the lists change: the sessions
/// ⌘↑ and ⌘↓ step through, and the project the Projets view keeps open. It draws nothing.
struct SidebarFollower: View {
    @Environment(SidebarModel.self) private var model
    @Environment(Navigation.self) private var navigation

    var body: some View {
        Color.clear
            .onChange(of: visibleSessionIDs, initial: true) { _, ids in
                navigation.visibleSessionIDs = ids
            }
            .onChange(of: keptOpenProject, initial: true) { _, project in
                if navigation.openProject != project { navigation.openProject = project }
            }
    }

    /// keptOpenProject is the project the Projets view keeps open: the open one while it still has a
    /// session, nil once its last one is archived or gone.
    private var keptOpenProject: String? {
        guard model.isLaidOut, let project = navigation.openProject else { return navigation.openProject }
        return model.projectSessions[project] != nil ? project : nil
    }

    /// visibleSessionIDs are the sessions ⌘↑ and ⌘↓ step through: those listed, or those of En cours
    /// when the view lists none.
    private var visibleSessionIDs: [String] {
        switch navigation.sidebarMode {
        case .recents:
            model.recents.map(\.id)
        case .projects where navigation.openProject != nil:
            (model.projectSessions[navigation.openProject ?? ""] ?? []).map(\.id)
        default:
            model.inProgress.map(\.id)
        }
    }
}

/// SidebarPage is one view of the sidebar, as the switcher names it, drawn from the SidebarModel of
/// the environment.
struct SidebarPage: View {
    let mode: SidebarMode
    @Environment(SidebarModel.self) private var model
    @Environment(SettingsModel.self) private var settings

    var body: some View {
        switch mode {
        case .inProgress:
            SessionListView(items: model.inProgress, onMove: moveSession, hint: hint(for: .inProgress))
        case .projects:
            ProjectsView()
        case .recents:
            SessionListView(items: model.recents, hint: hint(for: .recents))
        case .search:
            SearchView()
        }
    }

    /// hint is the hint of an empty view, once the views are laid out: an empty list before that
    /// is not yet filled.
    private func hint(for mode: SidebarMode) -> SidebarHint? {
        model.isLaidOut ? SidebarHint.hint(for: mode) : nil
    }

    private func moveSession(_ offsets: IndexSet, _ destination: Int) {
        let order = ManualOrdering.moving(
            model.inProgress.map(\.id), fromOffsets: offsets, toOffset: destination,
            order: settings.settings.order.sessions)
        try? settings.update { $0.order.sessions = order }
    }
}

#Preview("Light", traits: .fixedLayout(width: Size.sidebar, height: Size.settingsHeight)) {
    SidebarView {}.previewEnvironment(.light, navigation: Navigation(selection: .session("s1")))
}

#Preview("Dark", traits: .fixedLayout(width: Size.sidebar, height: Size.settingsHeight)) {
    SidebarView {}.previewEnvironment(.dark, navigation: Navigation(selection: .session("s1")))
}
