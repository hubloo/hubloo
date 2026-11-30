import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// SessionListView lists sessions as blocks: a click opens one, a swipe to the left or a right click
/// shows its actions, and, when onMove is given, a drag reorders the list. An empty list shows its
/// hint.
struct SessionListView: View {
    let sessions: [Hubloo_V1_Session]
    var showsProject = true
    var onMove: ((IndexSet, Int) -> Void)?
    /// hint is the line shown in place of the list while it has no session.
    var hint: SidebarHint?
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(\.theme) private var theme
    /// The session whose deletion waits for the user to confirm it.
    @State private var deleting: Hubloo_V1_Session?

    var body: some View {
        if sessions.isEmpty, let hint {
            hint.view.frame(maxHeight: .infinity, alignment: .top)
        } else {
            list
                .confirmationDialog(
                    "Supprimer la session ?", isPresented: isDeleting, titleVisibility: .visible, presenting: deleting
                ) { session in
                    Button(SessionAction.delete.title, role: .destructive) {
                        run(.delete, on: session.id)
                    }
                    Button("Annuler", role: .cancel) {}
                } message: { _ in
                    Text("La conversation sera supprimée définitivement.")
                }
        }
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private var list: some View {
        let lookup = ProjectLookup(store: store, sessions: sessions)
        return TimelineView(.everyMinute) { context in
            List {
                ForEach(sessions, id: \.id) { session in
                    row(session, now: context.date, lookup: lookup)
                }
                .onMove(perform: onMove)
            }
            .sidebarListStyle()
            .animation(Motion.standard, value: sessions.map(\.id))
        }
    }

    private func row(_ session: Hubloo_V1_Session, now: Date, lookup: ProjectLookup) -> some View {
        SessionBlock(
            SessionPresentation.summary(of: session, now: now, lookup: lookup),
            isSelected: navigation.selectedSessionID == session.id, showsProject: showsProject
        )
        .onTapGesture { navigation.open(session.id) }
        .sidebarRow()
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            ForEach(SessionAction.swiped(for: session).reversed()) { action in
                Button {
                    perform(action, on: session)
                } label: {
                    Label(action.title, systemImage: action.symbol.rawValue)
                }
                .tint(tint(of: action))
            }
        }
        .contextMenu {
            ForEach(SessionAction.available(for: session)) { action in
                if action.isDestructive { Divider() }
                Button(role: action.isDestructive ? .destructive : nil) {
                    perform(action, on: session)
                } label: {
                    Label(action.title, systemImage: action.symbol.rawValue)
                }
            }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { navigation.open(session.id) }
        .accessibilityActions {
            ForEach(SessionAction.available(for: session)) { action in
                Button(action.title) { perform(action, on: session) }
            }
        }
    }

    private func tint(of action: SessionAction) -> Color {
        switch action {
        case .delete: theme.danger
        case .markRead: theme.attention
        case .complete, .duplicate, .archive: theme.textSecondary
        }
    }

    /// perform runs an action, once the user confirmed it when it cannot be undone.
    private func perform(_ action: SessionAction, on session: Hubloo_V1_Session) {
        if action.isDestructive {
            deleting = session
        } else {
            run(action, on: session.id)
        }
    }

    private func run(_ action: SessionAction, on sessionID: String) {
        // The store shows the change once the service reflects it; a refused command leaves the
        // session as it is, which is what the list keeps showing.
        Task { try? await action.perform(on: sessionID, in: store) }
    }
}

extension View {
    /// sidebarListStyle strips a list of its own background, separators and selection, so the
    /// blocks draw everything.
    func sidebarListStyle() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.never)
            .environment(\.defaultMinListRowHeight, 0)
    }

    /// sidebarRow lays a block in a list without insets, background or separator.
    func sidebarRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

#Preview("Light") {
    SessionListView(sessions: PreviewFixtures.sessions())
        .frame(width: Size.sidebar, height: Size.settingsHeight)
        .previewEnvironment(.light, navigation: Navigation(selection: .session("s1")))
}

#Preview("Dark") {
    SessionListView(sessions: PreviewFixtures.sessions())
        .frame(width: Size.sidebar, height: Size.settingsHeight)
        .previewEnvironment(.dark, navigation: Navigation(selection: .session("s1")))
}
