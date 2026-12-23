import DesignSystem
import FeatureCore
import Kit
import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// SessionListView lists sessions as blocks, a group of chats as one block holding those of its
/// sessions, the agents of an execution as one block that opens their list: a click opens a session, on its group when it has one, or a group as it was left; a
/// swipe to the left or a right click shows the actions of a session, or "Ungroup" for a group;
/// and, when onMove is given, a drag reorders the list. An empty list shows its hint. The list holds
/// ids only: each block reads the row of its session or its group from the SidebarModel, so a
/// session that changes redraws its block alone.
struct SessionListView: View {
    let items: [TableListItem<String>]
    /// mode is the view of the sidebar the list is in.
    let mode: SidebarMode
    var showsFolder = true
    /// showsPlace is false where the task and the folder of the sessions show above the list already.
    var showsPlace = true
    /// showsGroup marks the blocks of the sessions of a group, which the list shows apart from it.
    var showsGroup = false
    var onMove: ((IndexSet, Int) -> Void)?
    /// hint is the line shown in place of the list while it has no session.
    var hint: SidebarHint?
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(SettingsModel.self) private var settings
    @Environment(SidebarModel.self) private var model
    @Environment(\.theme) private var theme
    /// The action that waits for the user to confirm it, with its session.
    @State private var asking: AskedAction?

    var body: some View {
        if items.isEmpty, let hint {
            hint.view.frame(maxHeight: .infinity, alignment: .top)
        } else {
            list
                .confirmation(asking?.action.confirmation, subject: $asking) { asked in
                    run(asked.action, on: asked.sessionID)
                }
        }
    }

    private var list: some View {
        TableList(items, onMove: onMove, onDrag: drag, swipeActions: swipeActions) { id in
            if SidebarRowID.groupID(of: id) != nil {
                if let box = model.groupRow(id) {
                    GroupRowView(box: box, model: model, perform: perform)
                        .environment(navigation)
                        .animationsFollowing(settings)
                }
            } else if SidebarRowID.isExecution(id) {
                if let box = model.executionRow(id) {
                    ExecutionRowView(box: box, mode: mode) { archiveAgents(id) }
                        .environment(navigation)
                        .animationsFollowing(settings)
                }
            } else if let box = model.sessionRow(id) {
                SessionRowView(
                    box: box, showsFolder: showsFolder, showsPlace: showsPlace, showsGroup: showsGroup, perform: perform
                )
                .environment(navigation)
                .animationsFollowing(settings)
            }
        }
    }

    /// drag carries a session alone out of the list, onto a chat; a group and an execution stay in the list.
    private func drag(_ rowID: String) -> TableListDrag? {
        guard SidebarRowID.groupID(of: rowID) == nil, !SidebarRowID.isExecution(rowID) else { return nil }
        navigation.draggedSessionID = rowID
        navigation.isDraggingTitle = false
        return TableListDrag(type: SessionDrag.typeIdentifier, value: rowID)
    }

    private func swipeActions(_ rowID: String) -> [TableListAction] {
        if let groupID = SidebarRowID.groupID(of: rowID) {
            let ungroup = GroupAction.ungroup
            return [
                TableListAction(
                    id: ungroup.id, title: ungroup.title, symbol: ungroup.symbol, tint: theme.actionNeutral,
                    isDestructive: false
                ) { navigation.dissolveGroup(groupID) }
            ]
        }
        if SidebarRowID.isExecution(rowID) {
            let archive = SessionAction.archive
            return [
                TableListAction(
                    id: archive.id, title: archive.title, symbol: archive.symbol, tint: tint(of: archive),
                    isDestructive: archive.isDestructive
                ) { archiveAgents(rowID) }
            ]
        }
        let sessionID = rowID
        return (model.sessionRow(sessionID)?.row.swiped ?? []).map { action in
            TableListAction(
                id: action.id, title: action.title, symbol: action.symbol, tint: tint(of: action),
                isDestructive: action.isDestructive
            ) {
                perform(action, on: sessionID)
            }
        }
    }

    /// archiveAgents archives the sessions of the execution of a row.
    private func archiveAgents(_ rowID: String) {
        for sessionID in model.executionRow(rowID)?.row.sessionIDs ?? [] { run(.archive, on: sessionID) }
    }

    private func tint(of action: SessionAction) -> Color {
        switch action {
        case .delete: theme.danger
        case .markRead, .complete, .duplicate, .archive: theme.actionNeutral
        }
    }

    /// perform runs an action, once the user confirmed it when it asks for it.
    private func perform(_ action: SessionAction, on sessionID: String) {
        if action.confirmation != nil {
            asking = AskedAction(action: action, sessionID: sessionID)
        } else {
            run(action, on: sessionID)
        }
    }

    private func run(_ action: SessionAction, on sessionID: String) {
        // The store shows the change once the service reflects it; a refused command leaves the
        // session as it is, which is what the list keeps showing.
        Task {
            guard (try? await action.perform(on: sessionID, in: store)) != nil else { return }
            // A duplicate is a new chat: its folder comes into the list of the user.
            if action == .duplicate { await FolderKeeper.addFolder(of: sessionID, store: store, settings: settings) }
        }
    }
}

/// AskedAction is an action of a session that waits for the user to confirm it.
private struct AskedAction {
    let action: SessionAction
    let sessionID: String
}

/// SessionRowView is the block of one session in a list, which follows the row of its box: a click
/// opens the session, on its group when it has one, a right click shows its actions, with the one
/// that takes it out of its group.
private struct SessionRowView: View {
    let box: SessionRowBox
    let showsFolder: Bool
    var showsPlace = true
    var showsGroup = false
    let perform: (SessionAction, String) -> Void
    @Environment(Navigation.self) private var navigation

    var body: some View {
        let row = box.row
        SessionBlock(
            showsPlace ? row.summary : row.summary.unplaced, isSelected: navigation.selectedSessionID == row.id,
            showsFolder: showsFolder,
            showsGroup: showsGroup && row.groupID != nil
        )
        .onTapGesture { open(row.id) }
        .contextMenu {
            if row.groupID != nil {
                Button {
                    navigation.leaveGroup(row.id)
                } label: {
                    Label(GroupAction.leave.title, systemImage: GroupAction.leave.symbol.rawValue)
                }
                Divider()
            }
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
            if row.groupID != nil {
                Button(GroupAction.leave.title) { navigation.leaveGroup(row.id) }
            }
            ForEach(row.actions) { action in
                Button(action.title) { perform(action, row.id) }
            }
        }
    }

    /// open opens the session sessionID; with ⌘ held, it adds it to the right of the active chat, in
    /// its group or a group the two form, as far as the screen holds it.
    private func open(_ sessionID: String) {
        #if os(macOS)
            if NSEvent.modifierFlags.contains(.command), let active = navigation.selectedSessionID,
                active != sessionID
            {
                if navigation.fits(chats: navigation.groups.count(placing: sessionID, beside: active)) {
                    navigation.place(sessionID, beside: active, side: .trailing)
                } else {
                    NSSound.beep()
                }
                return
            }
        #endif
        navigation.open(sessionID)
    }
}

/// GroupRowView is the block of a group of chats in a list, which follows the row of its box: the
/// blocks of its sessions, from left to right, under the line that names it. A click on the line
/// opens the group as it was left; a right click on it, or its swipe, ungroups it.
private struct GroupRowView: View {
    let box: GroupRowBox
    let model: SidebarModel
    let perform: (SessionAction, String) -> Void
    @Environment(Navigation.self) private var navigation

    var body: some View {
        let row = box.row
        GroupBlock(count: row.count, isShown: navigation.shownGroup?.id == row.groupID) {
            ForEach(row.sessionIDs, id: \.self) { sessionID in
                if let session = model.sessionRow(sessionID) {
                    SessionRowView(box: session, showsFolder: true, perform: perform)
                }
            }
        } open: {
            open(row)
        }
        .contextMenu {
            Button {
                navigation.dissolveGroup(row.groupID)
            } label: {
                Label(GroupAction.ungroup.title, systemImage: GroupAction.ungroup.symbol.rawValue)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityActions {
            Button(GroupAction.ungroup.title) { navigation.dissolveGroup(row.groupID) }
        }
    }

    /// open shows the group as it was left: its active chat, with the others beside it.
    private func open(_ row: GroupRow) {
        guard let group = navigation.groups.group(id: row.groupID) else { return }
        navigation.open(group.activeSessionID)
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
