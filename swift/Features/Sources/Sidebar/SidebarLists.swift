import DesignSystem
import FeatureCore
import Foundation
import Kit

/// SidebarLists lays out the sessions and the projects of the views of the sidebar. The archived
/// sessions, imported ones included, never show here: only the search finds them. A lookup places
/// the sessions in their projects; without one, a session's folder is its project.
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

    /// projects is the Projets view: the projects in the order the user dragged them, a new one on top.
    public static func projects(
        _ sessions: [Hubloo_V1_Session], order: ManualOrder, lookup: ProjectLookup = ProjectLookup()
    ) -> [ProjectGroup] {
        ManualOrdering.ordered(
            ProjectIndex.projects(from: active(sessions), lookup: lookup), order: order.projects, id: \.id,
            created: \.creation)
    }

    /// sessions is the second level of the Projets view: the sessions of the project projectID, in the
    /// order of En cours.
    public static func sessions(
        ofProject projectID: String, in sessions: [Hubloo_V1_Session], order: ManualOrder,
        lookup: ProjectLookup = ProjectLookup()
    ) -> [Hubloo_V1_Session] {
        inProgress(sessions, order: order).filter { lookup.place(of: $0)?.key == projectID }
    }

    /// visibleSessionIDs are the sessions ⌘↑ and ⌘↓ step through in mode: those listed, or those of
    /// En cours when the view lists none.
    public static func visibleSessionIDs(
        mode: SidebarMode, openProject: String?, sessions: [Hubloo_V1_Session], order: ManualOrder,
        lookup: ProjectLookup = ProjectLookup()
    ) -> [String] {
        switch mode {
        case .recents:
            return recents(sessions).map(\.id)
        case .projects where openProject != nil:
            return Self.sessions(ofProject: openProject ?? "", in: sessions, order: order, lookup: lookup).map(\.id)
        default:
            return inProgress(sessions, order: order).map(\.id)
        }
    }

    /// openProject is the project the Projets view keeps open: openProject while it still has a
    /// session, nil once its last one is archived or gone.
    public static func openProject(
        _ openProject: String?, in sessions: [Hubloo_V1_Session], lookup: ProjectLookup = ProjectLookup()
    ) -> String? {
        guard let openProject else { return nil }
        let exists = active(sessions).contains { lookup.place(of: $0)?.key == openProject }
        return exists ? openProject : nil
    }

    /// selectedProject is the project of the session sessionID, the open chat, which the Projets view
    /// marks as selected.
    public static func selectedProject(
        of sessionID: String?, in sessions: [Hubloo_V1_Session], lookup: ProjectLookup = ProjectLookup()
    ) -> String? {
        guard let sessionID, let session = sessions.first(where: { $0.id == sessionID }) else { return nil }
        return lookup.place(of: session)?.key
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

    /// active are the sessions the views list: neither archived nor a sub-agent, which lives in the
    /// chat of its session.
    private static func active(_ sessions: [Hubloo_V1_Session]) -> [Hubloo_V1_Session] {
        sessions.filter { !$0.archived && $0.parentSessionID.isEmpty }
    }
}
