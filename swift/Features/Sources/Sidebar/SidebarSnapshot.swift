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

/// SidebarRowID names the rows of the lists of the sidebar: a session by its id, a group of chats and an
/// execution by an id of its own, which no session bears.
public enum SidebarRowID {
    private static let groupPrefix = "group:"
    private static let executionPrefix = "execution:"

    /// group is the id of the row of the group groupID.
    public static func group(_ groupID: String) -> String {
        groupPrefix + groupID
    }

    /// groupID is the group a row id names, nil for the row of a session.
    public static func groupID(of rowID: String) -> String? {
        rowID.hasPrefix(groupPrefix) ? String(rowID.dropFirst(groupPrefix.count)) : nil
    }

    /// execution is the id of the row of the execution of the task taskID.
    public static func execution(_ taskID: String) -> String {
        executionPrefix + taskID
    }

    /// isExecution says a row id names an execution.
    public static func isExecution(_ rowID: String) -> Bool {
        rowID.hasPrefix(executionPrefix)
    }
}

/// FolderRow is what a row of the list of folders shows.
public struct FolderRow: Identifiable, Equatable, Sendable {
    public let id: String
    /// summary is the block of the folder.
    public var summary: FolderSummary
}

/// SidebarInput is what the views of the sidebar are laid out from: the sessions the store lists,
/// their git states, the folders of the user, the manual order and the time. The app reads it on
/// the main thread at once, without walking the sessions, and lays it out off the main thread.
public struct SidebarInput: Sendable {
    /// sessions are the sessions not archived, the most recently changed first.
    public var sessions: [Hubloo_V1_Session]
    /// gitStates are the git states of the sessions, by session id.
    public var gitStates: [String: Hubloo_V1_GitState]
    /// folders are the folders of the user, in their order.
    public var folders: FolderList
    /// order is the order the user dragged.
    public var order: ManualOrder
    /// now is the time the ages are written at.
    public var now: Date
    /// groups are the groups of chats, each shown as one row where its first session would stand.
    public var groups: ChatGroups
    /// groupSessions are the sessions of the groups that sessions leaves out, archived by the
    /// service on their own: their groups still show them.
    public var groupSessions: [Hubloo_V1_Session]
    /// tasks names the tasks the sessions are chats of.
    public var tasks: TaskLookup

    /// SidebarInput lays out sessions, with gitStates, in folders and in order, their ages written at
    /// now, the sessions of groups as their rows, with groupSessions, and the chats of tasks under
    /// their names.
    public init(
        sessions: [Hubloo_V1_Session], gitStates: [String: Hubloo_V1_GitState] = [:],
        folders: FolderList = FolderList(), order: ManualOrder, now: Date, groups: ChatGroups = ChatGroups(),
        groupSessions: [Hubloo_V1_Session] = [], tasks: TaskLookup = TaskLookup()
    ) {
        self.tasks = tasks
        self.sessions = sessions
        self.gitStates = gitStates
        self.folders = folders
        self.order = order
        self.now = now
        self.groups = groups
        self.groupSessions = groupSessions
    }

    /// lookup places the sessions in their folders.
    public var lookup: FolderLookup {
        FolderLookup(folders: folders, sessions: sessions, gitStates: gitStates)
    }
}

/// SidebarChanges is what changed from a SidebarSnapshot to the next: the rows to give their boxes
/// and the lists to hand again, so the main thread compares nothing.
public struct SidebarChanges: Sendable {
    /// sessions are the ids of the rows of sessions changed or new.
    public var sessions: [String] = []
    /// folders are the ids of the rows of folders changed or new.
    public var folders: [String] = []
    /// groups are the ids of the rows of groups changed or new.
    public var groups: [String] = []
    /// executions are the ids of the rows of executions changed or new.
    public var executions: [String] = []
    /// lists are the lists that changed.
    public var lists: Set<SidebarList> = []
}

/// SidebarList names a list of a SidebarSnapshot.
public enum SidebarList: Sendable, Hashable, CaseIterable {
    case inProgress, recents, folders, folderSessions, folderNames, folderOfSession, executions
}

/// SidebarSnapshot is every view of the sidebar laid out at once from a SidebarInput: the ids of
/// each list, in order and with their shapes, and the rows they show. It is pure, so the app builds
/// it off the main thread.
public struct SidebarSnapshot: Equatable, Sendable {
    /// rows are the rows of the sessions listed, and of the sessions of the groups, by id.
    public var rows: [String: SessionRow] = [:]
    /// groupRows are the rows of the groups of chats, by row id.
    public var groupRows: [String: GroupRow] = [:]
    /// executionRows are the rows of the executions, by row id.
    public var executionRows: [String: ExecutionRow] = [:]
    /// inProgress is the En cours view, a group or an execution one row where its first session would stand.
    public var inProgress: [TableListItem<String>] = []
    /// recents is the Récents view, a group or an execution one row where its latest session would stand.
    public var recents: [TableListItem<String>] = []
    /// folders is the Folders view, in the order of the list of the user.
    public var folders: [TableListItem<String>] = []
    /// folderRows are the rows of the folders, by id.
    public var folderRows: [String: FolderRow] = [:]
    /// folderSessions are the sessions of each folder, in the order of En cours, by folder id; a
    /// folder without a session listed has an empty list.
    public var folderSessions: [String: [TableListItem<String>]] = [:]
    /// folderNames are the names of the folders of the list, by id.
    public var folderNames: [String: String] = [:]
    /// folderOfSession is the folder of every session in one, sub-agents included, by session id.
    public var folderOfSession: [String: String] = [:]

    public init() {}

    /// SidebarSnapshot lays out input.
    public init(_ input: SidebarInput) {
        let lookup = input.lookup
        for session in input.sessions {
            if let folderID = lookup.folderID(of: session) { folderOfSession[session.id] = folderID }
        }
        let inProgressSessions = SidebarLists.inProgress(input.sessions, order: input.order)
        let grouped = input.groupSessions.filter { input.groups.group(of: $0.id) != nil }
        for session in inProgressSessions + grouped {
            rows[session.id] = SessionRow(
                id: session.id,
                summary: SessionPresentation.summary(of: session, now: input.now, lookup: lookup, tasks: input.tasks),
                actions: SessionAction.available(for: session), swiped: SessionAction.swiped(for: session),
                groupID: input.groups.group(of: session.id)?.id)
        }
        for group in input.groups.groups {
            let sessionIDs = group.sessionIDs.filter { rows[$0] != nil }
            guard !sessionIDs.isEmpty else { continue }
            let id = SidebarRowID.group(group.id)
            groupRows[id] = GroupRow(id: id, groupID: group.id, count: group.sessionIDs.count, sessionIDs: sessionIDs)
        }
        let executionOf = gatherExecutions(of: inProgressSessions, input)
        inProgress = rowItems(inProgressSessions.map(\.id), groups: input.groups, executionOf: executionOf)
        recents = rowItems(
            SidebarLists.recents(input.sessions).map(\.id), groups: input.groups, executionOf: executionOf)
        let groups = SidebarLists.folders(input.sessions, lookup: lookup)
        for group in groups {
            folderRows[group.id] = FolderRow(id: group.id, summary: group.summary(now: input.now, tasks: input.tasks))
            folderNames[group.id] = group.name
            folderSessions[group.id] = []
        }
        var placed: Set<[String]> = []
        for session in inProgressSessions {
            guard let folderID = folderOfSession[session.id] else { continue }
            if let execution = executionOf[session.id].flatMap({ executionRows[$0] }) {
                guard placed.insert([folderID, execution.id]).inserted else { continue }
                folderSessions[folderID, default: []].append(Self.item(for: execution))
            } else {
                folderSessions[folderID, default: []].append(item(for: session.id, showsFolder: false))
            }
        }
        folders = groups.map { TableListItem(id: $0.id, shape: folderRows[$0.id]?.summary.lineCount ?? 0) }
    }

    /// gatherExecutions makes the rows of the executions sessions work for, and returns the row of each of
    /// those sessions.
    private mutating func gatherExecutions(of sessions: [Hubloo_V1_Session], _ input: SidebarInput) -> [String: String]
    {
        var found: [String: (execution: TaskLookup.Execution, agents: [Hubloo_V1_Session])] = [:]
        for session in sessions {
            guard let execution = input.tasks.execution(of: session) else { continue }
            found[execution.task.id, default: (execution, [])].agents.append(session)
        }
        var executionOf: [String: String] = [:]
        for (execution, agents) in found.values {
            guard let row = ExecutionRow(execution, agents: agents, rows: rows, now: input.now) else { continue }
            executionRows[row.id] = row
            for agent in agents { executionOf[agent.id] = row.id }
        }
        return executionOf
    }

    private static func item(for execution: ExecutionRow) -> TableListItem<String> {
        TableListItem(id: execution.id, shape: execution.summary.lineCount())
    }

    private func item(for id: String, showsFolder: Bool) -> TableListItem<String> {
        TableListItem(id: id, shape: rows[id]?.summary.lineCount(showsFolder: showsFolder) ?? 0)
    }

    /// rowItems are the rows of a list of the sessions ids, in their order, the sessions of a group
    /// gathered into the row of the group, and the agents of an execution, by executionOf, into its own,
    /// where the first of them stands. The user made the group: it comes first.
    private func rowItems(
        _ ids: [String], groups: ChatGroups, executionOf: [String: String]
    ) -> [TableListItem<String>] {
        var placed: Set<String> = []
        return ids.compactMap { id in
            guard let group = groups.group(of: id) else {
                guard let execution = executionOf[id].flatMap({ executionRows[$0] }) else {
                    return item(for: id, showsFolder: true)
                }
                return placed.insert(execution.id).inserted ? Self.item(for: execution) : nil
            }
            let rowID = SidebarRowID.group(group.id)
            guard placed.insert(rowID).inserted, let row = groupRows[rowID] else { return nil }
            return TableListItem(id: rowID, shape: Self.shape(of: row.sessionIDs.map { rows[$0]?.summary }))
        }
    }

    /// shape is the shape of the row of a group whose sessions show summaries: it tells apart the
    /// heights the blocks of the sessions add up to, and never equals the shape of a session alone.
    static func shape(of summaries: [SessionSummary?]) -> Int {
        summaries.reduce(1_000_000) { shape, summary in
            switch summary?.lineCount(showsFolder: true) ?? 0 {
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
        changes.folders = folderRows.compactMap { id, row in previous.folderRows[id] == row ? nil : id }
        changes.groups = groupRows.compactMap { id, row in previous.groupRows[id] == row ? nil : id }
        changes.executions = executionRows.compactMap { id, row in previous.executionRows[id] == row ? nil : id }
        let differs: [SidebarList: Bool] = [
            .inProgress: inProgress != previous.inProgress, .recents: recents != previous.recents,
            .folders: folders != previous.folders, .folderSessions: folderSessions != previous.folderSessions,
            .folderNames: folderNames != previous.folderNames,
            .folderOfSession: folderOfSession != previous.folderOfSession,
            .executions: executionRows.keys != previous.executionRows.keys,
        ]
        changes.lists = Set(differs.filter(\.value).keys)
        return changes
    }
}
