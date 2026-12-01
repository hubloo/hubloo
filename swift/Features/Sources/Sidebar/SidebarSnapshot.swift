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

    /// SidebarInput lays out sessions, placed by gitStates and projectsByMachine, in order, their ages
    /// written at now.
    public init(
        sessions: [Hubloo_V1_Session], gitStates: [String: Hubloo_V1_GitState] = [:],
        projectsByMachine: [String: [String: Hubloo_V1_Project]] = [:], order: ManualOrder, now: Date
    ) {
        self.sessions = sessions
        self.gitStates = gitStates
        self.projectsByMachine = projectsByMachine
        self.order = order
        self.now = now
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
    /// rows are the rows of the sessions listed, by id.
    public var rows: [String: SessionRow] = [:]
    /// inProgress is the En cours view.
    public var inProgress: [TableListItem<String>] = []
    /// recents is the Récents view.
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
        for session in inProgressSessions {
            rows[session.id] = SessionRow(
                id: session.id, summary: SessionPresentation.summary(of: session, now: input.now, lookup: lookup),
                actions: SessionAction.available(for: session), swiped: SessionAction.swiped(for: session))
        }
        inProgress = inProgressSessions.map { item(for: $0.id, showsProject: true) }
        recents = SidebarLists.recents(input.sessions).map { item(for: $0.id, showsProject: true) }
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

    /// changes are what differs from previous: the rows changed or new, and the lists changed.
    public func changes(since previous: SidebarSnapshot) -> SidebarChanges {
        var changes = SidebarChanges()
        changes.sessions = rows.compactMap { id, row in previous.rows[id] == row ? nil : id }
        changes.projects = projectRows.compactMap { id, row in previous.projectRows[id] == row ? nil : id }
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
