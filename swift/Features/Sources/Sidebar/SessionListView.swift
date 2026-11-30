import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// SessionListView lists sessions as blocks: a click opens one, a swipe to the left or a right click
/// shows its actions, and, when onMove is given, a drag reorders the list.
struct SessionListView: View {
    let sessions: [Hubloo_V1_Session]
    var showsProject = true
    var onMove: ((IndexSet, Int) -> Void)?
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(SettingsModel.self) private var settings
    @Environment(\.theme) private var theme

    var body: some View {
        TimelineView(.everyMinute) { context in
            List {
                ForEach(sessions, id: \.id) { session in
                    row(session, now: context.date)
                }
                .onMove(perform: onMove)
            }
            .sidebarListStyle()
            .animation(Motion.standard, value: sessions.map(\.id))
        }
    }

    private func row(_ session: Hubloo_V1_Session, now: Date) -> some View {
        SessionBlock(
            SessionPresentation.summary(of: session, now: now),
            isSelected: navigation.selectedSessionID == session.id, showsProject: showsProject
        )
        .onTapGesture { navigation.open(session.id) }
        .sidebarRow()
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            ForEach(SessionAction.available(for: session).reversed()) { action in
                Button {
                    perform(action, on: session.id)
                } label: {
                    Label(action.title, systemImage: action.symbol.rawValue)
                }
                .tint(action == .archive ? theme.textSecondary : theme.attention)
            }
        }
        .contextMenu {
            ForEach(SessionAction.available(for: session)) { action in
                Button {
                    perform(action, on: session.id)
                } label: {
                    Label(action.title, systemImage: action.symbol.rawValue)
                }
            }
        }
        .accessibilityAddTraits(.isButton)
    }

    private func perform(_ action: SessionAction, on sessionID: String) {
        // The store shows the change once the service reflects it; a refused command leaves the
        // session as it is, which is what the list keeps showing.
        Task { try? await action.perform(on: sessionID, in: store, settings: settings) }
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
