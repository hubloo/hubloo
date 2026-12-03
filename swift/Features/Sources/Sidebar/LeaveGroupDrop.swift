import DesignSystem
import FeatureCore
import SwiftUI

/// LeaveGroupDrop lets the title of a chat of a group, dragged onto the lists of the sidebar, take
/// the session out of its group: the lists say so while it hovers them, and a drop leaves the
/// session alone in the sidebar, its agent going on. A row of the sidebar dragged over them, a
/// session of a group in the Folders view included, changes nothing: the list reorders its own rows.
struct LeaveGroupDrop: ViewModifier {
    @Environment(Navigation.self) private var navigation
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .onDrop(
                of: [SessionDrag.type],
                delegate: LeaveGroupDropDelegate(navigation: navigation, isTargeted: $isTargeted)
            )
            .overlay {
                if isTargeted {
                    DropZone(GroupAction.leave.title)
                }
            }
    }

    /// leaves says a drop of the session dragged takes it out of its group: it has one, and the drag
    /// started on the title of its chat.
    nonisolated static func leaves(_ dragged: String?, fromTitle: Bool, groups: ChatGroups) -> Bool {
        fromTitle && dragged.flatMap { groups.group(of: $0) } != nil
    }
}

/// LeaveGroupDropDelegate follows a drag over the lists of the sidebar.
@MainActor
private struct LeaveGroupDropDelegate: DropDelegate {
    let navigation: Navigation
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        LeaveGroupDrop.leaves(
            navigation.draggedSessionID, fromTitle: navigation.isDraggingTitle, groups: navigation.groups)
    }

    func dropEntered(info: DropInfo) {
        isTargeted = validateDrop(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .forbidden)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard let dragged = navigation.draggedSessionID, validateDrop(info: info) else { return false }
        navigation.draggedSessionID = nil
        navigation.leaveGroup(dragged)
        return true
    }
}
