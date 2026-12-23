import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// FoldersView is the Folders view, in two levels: the folders of the user in the order of their
/// list, the one of the open chat selected, then, once one is clicked, its sessions under a line
/// back to the list, those of a group of chats marked, as a group may span folders. Going in and
/// back slides as the views of the sidebar do.
struct FoldersView: View {
    @Environment(SidebarModel.self) private var model
    @Environment(Navigation.self) private var navigation

    var body: some View {
        let open = navigation.openFolder.flatMap { model.folderNames[$0] == nil ? nil : $0 }
        SlidingPages(open) { _, folder in
            folder == nil ? .backward : .forward
        } content: { folderID in
            if let folderID {
                VStack(spacing: Spacing.xxs) {
                    SidebarBackButton(model.folderNames[folderID] ?? "") { navigation.openFolder = nil }
                    SessionListView(
                        items: model.folderSessions[folderID] ?? [], mode: .folders, showsFolder: false,
                        showsGroup: true, hint: model.isLaidOut ? .emptyFolder : nil)
                }
            } else {
                FolderListView(items: model.folders)
            }
        }
    }
}

/// FolderListView lists the folders as blocks, reordered by dragging, or its hint while there is none.
/// A right click or a swipe removes a folder from the list, its sessions left as they are.
private struct FolderListView: View {
    let items: [TableListItem<String>]
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation
    @Environment(SidebarModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if items.isEmpty, model.isLaidOut, let hint = SidebarHint.hint(for: .folders) {
            hint.view.frame(maxHeight: .infinity, alignment: .top)
        } else {
            TableList(items, onMove: move, swipeActions: swipeActions) { id in
                if let box = model.folderRow(id) {
                    FolderRowView(box: box, remove: remove)
                        .environment(navigation)
                        .environment(model)
                        .animationsFollowing(settings)
                }
            }
        }
    }

    private func move(_ offsets: IndexSet, _ destination: Int) {
        let listed = items.map(\.id)
        try? settings.update { settings in
            // The list moves the folders it shows, which are those of the settings, in their order.
            guard settings.folders.folders.map(\.id) == listed else { return }
            settings.folders.move(fromOffsets: offsets, toOffset: destination)
        }
    }

    private func swipeActions(_ folderID: String) -> [TableListAction] {
        [
            TableListAction(
                id: FolderAction.remove.id, title: FolderAction.remove.title, symbol: FolderAction.remove.symbol,
                tint: theme.actionNeutral, isDestructive: false
            ) { remove(folderID) }
        ]
    }

    private func remove(_ folderID: String) {
        try? settings.update { $0.folders.remove(folderID) }
    }
}

/// FolderRowView is the block of one folder, which follows the row of its box, selected while it
/// holds the open chat; a click opens its sessions, a right click offers to remove it.
private struct FolderRowView: View {
    let box: FolderRowBox
    let remove: (String) -> Void
    @Environment(Navigation.self) private var navigation
    @Environment(SidebarModel.self) private var model

    var body: some View {
        let row = box.row
        let selected = navigation.selectedSessionID.flatMap { model.folderOfSession[$0] }
        FolderBlock(row.summary, isSelected: row.id == selected)
            .onTapGesture { open(row.id) }
            .contextMenu {
                Button {
                    remove(row.id)
                } label: {
                    Label(FolderAction.remove.title, systemImage: FolderAction.remove.symbol.rawValue)
                }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open(row.id) }
            .accessibilityActions {
                Button(FolderAction.remove.title) { remove(row.id) }
            }
    }

    private func open(_ folderID: String) {
        navigation.openFolder = folderID
    }
}

/// FolderAction is what a folder of the list offers.
enum FolderAction: String {
    /// remove takes the folder out of the list, on every machine, and leaves its sessions and the
    /// disk as they are.
    case remove

    var id: String { rawValue }

    var title: String {
        switch self {
        case .remove: String(localized: "Remove Folder", bundle: #bundle)
        }
    }

    var symbol: Symbol {
        switch self {
        case .remove: .folderRemove
        }
    }
}

#Preview("Light") {
    SidebarView {}
        .frame(width: Size.sidebar, height: Size.editorHeight)
        .previewEnvironment(.light, navigation: Navigation(sidebarMode: .folders))
}

#Preview("Dark") {
    SidebarView {}
        .frame(width: Size.sidebar, height: Size.editorHeight)
        .previewEnvironment(.dark, navigation: Navigation(sidebarMode: .folders))
}
