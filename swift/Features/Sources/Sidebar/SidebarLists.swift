import DesignSystem
import FeatureCore
import Foundation
import Kit

/// SidebarLists lays out the sessions and the folders of the views of the sidebar. The archived
/// sessions, imported ones included, never show here: only the search finds them. A lookup places
/// the sessions in the folders of the user.
public enum SidebarLists {
    /// inProgress is the En cours view: the sessions in the order the user dragged them, a new one on
    /// top, and an imported one the app relaunched as if created when it was relaunched.
    public static func inProgress(_ sessions: [Hubloo_V1_Session], order: ManualOrder) -> [Hubloo_V1_Session] {
        ManualOrdering.ordered(active(sessions), order: order.sessions, id: \.id) {
            order.relaunches[$0.id] ?? $0.creation
        }
    }

    /// recents is the Récents view: the sessions by their last change, the latest first.
    public static func recents(_ sessions: [Hubloo_V1_Session]) -> [Hubloo_V1_Session] {
        active(sessions).sorted { lhs, rhs in
            lhs.lastChange != rhs.lastChange ? lhs.lastChange > rhs.lastChange : lhs.id < rhs.id
        }
    }

    /// folders is the Folders view: the folders of the user in the order of their list, each with
    /// its sessions, a folder without any as well.
    public static func folders(_ sessions: [Hubloo_V1_Session], lookup: FolderLookup) -> [FolderGroup] {
        FolderIndex.folders(from: active(sessions), lookup: lookup)
    }

    /// sessions is the second level of the Folders view: the sessions of the folder folderID, in the
    /// order of En cours.
    public static func sessions(
        ofFolder folderID: String, in sessions: [Hubloo_V1_Session], order: ManualOrder, lookup: FolderLookup
    ) -> [Hubloo_V1_Session] {
        inProgress(sessions, order: order).filter { lookup.folderID(of: $0) == folderID }
    }

    /// visibleSessionIDs are the sessions ⌘↑ and ⌘↓ step through in mode: those listed, or those of
    /// En cours when the view lists none.
    public static func visibleSessionIDs(
        mode: SidebarMode, openFolder: String?, sessions: [Hubloo_V1_Session], order: ManualOrder,
        lookup: FolderLookup = FolderLookup()
    ) -> [String] {
        switch mode {
        case .recents:
            return recents(sessions).map(\.id)
        case .folders where openFolder != nil:
            return Self.sessions(ofFolder: openFolder ?? "", in: sessions, order: order, lookup: lookup).map(\.id)
        default:
            return inProgress(sessions, order: order).map(\.id)
        }
    }

    /// openFolder is the folder the Folders view keeps open: openFolder while the list of the user
    /// holds it, whatever its sessions, nil once the user removed it.
    public static func openFolder(_ openFolder: String?, in folders: FolderList) -> String? {
        guard let openFolder, folders.folder(openFolder) != nil else { return nil }
        return openFolder
    }

    /// selectedFolder is the folder of the session sessionID, the open chat, which the Folders view
    /// marks as selected.
    public static func selectedFolder(
        of sessionID: String?, in sessions: [Hubloo_V1_Session], lookup: FolderLookup
    ) -> String? {
        guard let sessionID, let session = sessions.first(where: { $0.id == sessionID }) else { return nil }
        return lookup.folderID(of: session)
    }

    /// orderKeepingGroup is the manual order once the session sessionID joined its group in groups,
    /// so the row of the group stays where it stood in En cours: a session listed above the others of
    /// its group, as a new one is, would bring the row up with it, so it moves right after the first
    /// of them, as a drag would put it. Nil when the row stays where it stands without a change.
    public static func orderKeepingGroup(
        joinedBy sessionID: String, groups: ChatGroups, sessions: [Hubloo_V1_Session], order: ManualOrder
    ) -> [String]? {
        guard let group = groups.group(of: sessionID) else { return nil }
        let listed = inProgress(sessions, order: order).map(\.id)
        guard let joined = listed.firstIndex(of: sessionID),
            let first = listed.firstIndex(where: { $0 != sessionID && group.contains($0) }), joined < first
        else { return nil }
        return ManualOrdering.moving(
            listed, fromOffsets: IndexSet(integer: joined), toOffset: first + 1, order: order.sessions)
    }

    /// active are the sessions the views list: neither archived, nor the small chat of a task, nor a
    /// sub-agent, which lives in the chat of its session.
    private static func active(_ sessions: [Hubloo_V1_Session]) -> [Hubloo_V1_Session] {
        sessions.filter { $0.isListed && $0.parentSessionID.isEmpty }
    }
}
