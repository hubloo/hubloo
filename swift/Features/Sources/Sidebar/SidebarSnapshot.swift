import DesignSystem
import FeatureCore
import Foundation
import Kit

/// SessionRow is what a row of a list of sessions shows and offers, written once for every view of
/// the sidebar rather than by each row as it draws.
public struct SessionRow: Identifiable, Equatable, Sendable {
    public let id: String
    /// summary is the block of the session.
    public var summary: SessionSummary
    /// actions are the actions of its right-click menu, in their order.
    public var actions: [SessionAction]
    /// swiped are the actions its swipe reveals.
    public var swiped: [SessionAction]
    /// groupID is the group of chats of the session, nil for a session alone.
    public var groupID: String?
}

/// GroupRow is what the row of a group of chats shows: the blocks of its sessions, from left to
/// right, as one row of the lists that hold it.
public struct GroupRow: Identifiable, Equatable, Sendable {
    /// id is the id of the row in the lists, SidebarRowID.group(groupID).
    public let id: String
    public let groupID: String
    /// count is how many sessions the group holds.
    public var count: Int
    /// sessionIDs are the sessions the row shows, from left to right: those of the group the
    /// sidebar has a row for.
    public var sessionIDs: [String]
}

/// SidebarRowID names the rows of the lists of the sidebar: a session by its id, a group of chats
/// by an id of its own, which no session bears.
public enum SidebarRowID {
    private static let groupPrefix = "group:"

    /// group is the id of the row of the group groupID.
    public static func group(_ groupID: String) -> String {
        groupPrefix + groupID
    }

    /// groupID is the group a row id names, nil for the row of a session.
    public static func groupID(of rowID: String) -> String? {
        rowID.hasPrefix(groupPrefix) ? String(rowID.dropFirst(groupPrefix.count)) : nil
    }
}

/// ProjectRow is what a row of the list of projects shows.
public struct ProjectRow: Identifiable, Equatable, Sendable {
    public let id: String
    /// summary is the block of the project.
    public var summary: ProjectSummary
}

/// SidebarInput is what the views of the sidebar are laid out from: the sessions the store lists,
/// the git states and projects that place them, the manual order and the time. The app reads it on
/// the main thread at once, without walking the sessions, and lays it out off the main thread.
public struct SidebarInput: Sendable {
    /// sessions are the sessions not archived, the most recently changed first.
    public var sessions: [Hubloo_V1_Session]
    /// gitStates are the git states of the sessions, by session id.
    public var gitStates: [String: Hubloo_V1_GitState]
    /// projectsByMachine are the projects of the machines, by machine id then project id.
    public var projectsByMachine: [String: [String: Hubloo_V1_Project]]
    /// order is the order the user dragged.
    public var order: ManualOrder
    /// now is the time the ages are written at.
    public var now: Date
    /// groups are the groups of chats, each shown as one row where its first session would stand.
    public var groups: ChatGroups
    /// groupSessions are the sessions of the groups that sessions leaves out, archived by the
    /// service on their own: their groups still show them.
    public var groupSessions: [Hubloo_V1_Session]

    /// SidebarInput lays out sessions, placed by gitStates and projectsByMachine, in order, their ages
    /// written at now, the sessions of groups as their rows, with groupSessions.
    public init(
        sessions: [Hubloo_V1_Session], gitStates: [String: Hubloo_V1_GitState] = [:],
        projectsByMachine: [String: [String: Hubloo_V1_Project]] = [:], order: ManualOrder, now: Date,
        groups: ChatGroups = ChatGroups(), groupSessions: [Hubloo_V1_Session] = []
    ) {
        self.sessions = sessions
        self.gitStates = gitStates
        self.projectsByMachine = projectsByMachine
        self.order = order
        self.now = now
        self.groups = groups
        self.groupSessions = groupSessions
    }

    /// lookup places the sessions in their projects.
    public var lookup: ProjectLookup {
        ProjectLookup(sessions: sessions, gitStates: gitStates, projectsByMachine: projectsByMachine)
    }
}

/// SidebarChanges is what changed from a SidebarSnapshot to the next: the rows to give their boxes
/// and the lists to hand again, so the main thread compares nothing.
public struct SidebarChanges: Sendable {
    /// sessions are the ids of the rows of sessions changed or new.
    public var sessions: [String] = []
    /// projects are the ids of the rows of projects changed or new.
    public var projects: [String] = []
    /// groups are the ids of the rows of groups changed or new.
    public var groups: [String] = []
    /// lists are the lists that changed.
    public var lists: Set<SidebarList> = []
}

/// SidebarList names a list of a SidebarSnapshot.
public enum SidebarList: Sendable, Hashable, CaseIterable {
    case inProgress, recents, projects, projectSessions, projectNames, projectOfSession
}

/// SidebarSnapshot is every view of the sidebar laid out at once from a SidebarInput: the ids of
/// each list, in order and with their shapes, and the rows they show. It is pure, so the app builds
/// it off the main thread.
public struct SidebarSnapshot: Equatable, Sendable {
    /// rows are the rows of the sessions listed, and of the sessions of the groups, by id.
    public var rows: [String: SessionRow] = [:]
    /// groupRows are the rows of the groups of chats, by row id.
    public var groupRows: [String: GroupRow] = [:]
    /// inProgress is the En cours view, a group one row where its first session would stand.
    public var inProgress: [TableListItem<String>] = []
    /// recents is the Récents view, a group one row where its latest session would stand.
    public var recents: [TableListItem<String>] = []
    /// projects is the Projets view.
    public var projects: [TableListItem<String>] = []
    /// projectRows are the rows of the projects, by id.
    public var projectRows: [String: ProjectRow] = [:]
    /// projectSessions are the sessions of each project, in the order of En cours, by project id;
    /// a project without a session listed has none.
    public var projectSessions: [String: [TableListItem<String>]] = [:]
    /// projectNames are the names of the projects of every session, sub-agents included, by id.
    public var projectNames: [String: String] = [:]
    /// projectOfSession is the project of every session, sub-agents included, by session id.
    public var projectOfSession: [String: String] = [:]

    public init() {}

    /// SidebarSnapshot lays out input.
    public init(_ input: SidebarInput) {
        let lookup = input.lookup
        var places: [String: ProjectPlace] = [:]
        for session in input.sessions {
            if let place = lookup.place(of: session) { places[session.id] = place }
        }
        projectOfSession = places.mapValues(\.key)
        let inProgressSessions = SidebarLists.inProgress(input.sessions, order: input.order)
        let grouped = input.groupSessions.filter { input.groups.group(of: $0.id) != nil }
        for session in inProgressSessions + grouped {
            rows[session.id] = SessionRow(
                id: session.id, summary: SessionPresentation.summary(of: session, now: input.now, lookup: lookup),
                actions: SessionAction.available(for: session), swiped: SessionAction.swiped(for: session),
                groupID: input.groups.group(of: session.id)?.id)
        }
        for group in input.groups.groups {
            let sessionIDs = group.sessionIDs.filter { rows[$0] != nil }
            guard !sessionIDs.isEmpty else { continue }
            let id = SidebarRowID.group(group.id)
            groupRows[id] = GroupRow(id: id, groupID: group.id, count: group.sessionIDs.count, sessionIDs: sessionIDs)
        }
        inProgress = rowItems(inProgressSessions.map(\.id), groups: input.groups)
        recents = rowItems(SidebarLists.recents(input.sessions).map(\.id), groups: input.groups)
        for session in inProgressSessions {
            guard let project = places[session.id]?.key else { continue }
            projectSessions[project, default: []].append(item(for: session.id, showsProject: false))
        }
        let groups = SidebarLists.projects(input.sessions, order: input.order, lookup: lookup)
        for group in groups {
            projectRows[group.id] = ProjectRow(id: group.id, summary: group.summary(now: input.now))
        }
        projects = groups.map { TableListItem(id: $0.id, shape: projectRows[$0.id]?.summary.lineCount ?? 0) }
        for group in ProjectIndex.projects(from: input.sessions, lookup: lookup) {
            projectNames[group.id] = group.name
        }
    }

    private func item(for id: String, showsProject: Bool) -> TableListItem<String> {
        TableListItem(id: id, shape: rows[id]?.summary.lineCount(showsProject: showsProject) ?? 0)
    }

    /// rowItems are the rows of a list of the sessions ids, in their order, the sessions of a group
    /// gathered into the row of the group, where the first of them stands.
    private func rowItems(_ ids: [String], groups: ChatGroups) -> [TableListItem<String>] {
        var placed: Set<String> = []
        return ids.compactMap { id in
            guard let group = groups.group(of: id) else { return item(for: id, showsProject: true) }
            let rowID = SidebarRowID.group(group.id)
            guard placed.insert(rowID).inserted, let row = groupRows[rowID] else { return nil }
            return TableListItem(id: rowID, shape: Self.shape(of: row.sessionIDs.map { rows[$0]?.summary }))
        }
    }

    /// shape is the shape of the row of a group whose sessions show summaries: it tells apart the
    /// heights the blocks of the sessions add up to, and never equals the shape of a session alone.
    static func shape(of summaries: [SessionSummary?]) -> Int {
        summaries.reduce(1_000_000) { shape, summary in
            switch summary?.lineCount(showsProject: true) ?? 0 {
            case 1: shape + 10_000
            case 2: shape + 100
            default: shape + 1
            }
        }
    }

    /// changes are what differs from previous: the rows changed or new, and the lists changed.
    public func changes(since previous: SidebarSnapshot) -> SidebarChanges {
        var changes = SidebarChanges()
        changes.sessions = rows.compactMap { id, row in previous.rows[id] == row ? nil : id }
        changes.projects = projectRows.compactMap { id, row in previous.projectRows[id] == row ? nil : id }
        changes.groups = groupRows.compactMap { id, row in previous.groupRows[id] == row ? nil : id }
        let differs: [SidebarList: Bool] = [
            .inProgress: inProgress != previous.inProgress, .recents: recents != previous.recents,
            .projects: projects != previous.projects, .projectSessions: projectSessions != previous.projectSessions,
            .projectNames: projectNames != previous.projectNames,
            .projectOfSession: projectOfSession != previous.projectOfSession,
        ]
        changes.lists = Set(differs.filter(\.value).keys)
        return changes
    }
}
