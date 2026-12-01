import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// SessionListView lists sessions as blocks: a click opens one, a swipe to the left or a right click
/// shows its actions, and, when onMove is given, a drag reorders the list. An empty list shows its
/// hint. The list holds ids only: each block reads the row of its session from the SidebarModel, so
/// a session that changes redraws its block alone.
struct SessionListView: View {
    let items: [TableListItem<String>]
    var showsProject = true
    var onMove: ((IndexSet, Int) -> Void)?
    /// hint is the line shown in place of the list while it has no session.
    var hint: SidebarHint?
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(SettingsModel.self) private var settings
    @Environment(SidebarModel.self) private var model
    @Environment(\.theme) private var theme
    /// The session whose deletion waits for the user to confirm it.
    @State private var deleting: String?

    var body: some View {
        if items.isEmpty, let hint {
            hint.view.frame(maxHeight: .infinity, alignment: .top)
        } else {
            list
                .confirmationDialog(
                    LocalizedStringResource("Delete this session?", bundle: #bundle), isPresented: isDeleting,
                    titleVisibility: .visible, presenting: deleting
                ) { sessionID in
                    Button(SessionAction.delete.title, role: .destructive) {
                        run(.delete, on: sessionID)
                    }
                    Button(LocalizedStringResource("Cancel", bundle: #bundle), role: .cancel) {}
                } message: { _ in
                    Text("The conversation will be permanently deleted.", bundle: #bundle)
                }
        }
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private var list: some View {
        TableList(items, onMove: onMove, swipeActions: swipeActions) { id in
            if let box = model.sessionRow(id) {
                SessionRowView(box: box, showsProject: showsProject, perform: perform)
                    .environment(navigation)
                    .animationsFollowing(settings)
            }
        }
    }

    private func swipeActions(_ sessionID: String) -> [TableListAction] {
        (model.sessionRow(sessionID)?.row.swiped ?? []).map { action in
            TableListAction(
                id: action.id, title: action.title, symbol: action.symbol, tint: tint(of: action),
                isDestructive: action.isDestructive
            ) {
                perform(action, on: sessionID)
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
    private func perform(_ action: SessionAction, on sessionID: String) {
        if action.isDestructive {
            deleting = sessionID
        } else {
            run(action, on: sessionID)
        }
    }

    private func run(_ action: SessionAction, on sessionID: String) {
        // The store shows the change once the service reflects it; a refused command leaves the
        // session as it is, which is what the list keeps showing.
        Task { try? await action.perform(on: sessionID, in: store) }
    }
}

/// SessionRowView is the block of one session in a list, which follows the row of its box: a click
/// opens the session, a right click shows its actions.
private struct SessionRowView: View {
    let box: SessionRowBox
    let showsProject: Bool
    let perform: (SessionAction, String) -> Void
    @Environment(Navigation.self) private var navigation

    var body: some View {
        let row = box.row
        SessionBlock(row.summary, isSelected: navigation.selectedSessionID == row.id, showsProject: showsProject)
            .onTapGesture { navigation.open(row.id) }
            .contextMenu {
                ForEach(row.actions) { action in
                    if action.isDestructive { Divider() }
                    Button(role: action.isDestructive ? .destructive : nil) {
                        perform(action, row.id)
                    } label: {
                        Label(action.title, systemImage: action.symbol.rawValue)
                    }
                }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { navigation.open(row.id) }
            .accessibilityActions {
                ForEach(row.actions) { action in
                    Button(action.title) { perform(action, row.id) }
                }
            }
    }
}

#Preview("Light") {
    SidebarView {}
        .frame(width: Size.sidebar, height: Size.settingsHeight)
        .previewEnvironment(.light, navigation: Navigation(selection: .session("s1")))
}

#Preview("Dark") {
    SidebarView {}
        .frame(width: Size.sidebar, height: Size.settingsHeight)
        .previewEnvironment(.dark, navigation: Navigation(selection: .session("s1")))
}
