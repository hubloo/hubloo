import DesignSystem
import FeatureCore
import Foundation
import Kit
import Observation
import os

/// SessionRowBox holds the row of one session, observed on its own: a session that changes redraws
/// its row alone, never the list.
@MainActor @Observable
public final class SessionRowBox {
    /// row is what the row shows.
    public internal(set) var row: SessionRow

    init(_ row: SessionRow) {
        self.row = row
    }
}

/// FolderRowBox holds the row of one folder, observed on its own.
@MainActor @Observable
public final class FolderRowBox {
    /// row is what the row shows.
    public internal(set) var row: FolderRow

    init(_ row: FolderRow) {
        self.row = row
    }
}

/// GroupRowBox holds the row of one group of chats, observed on its own.
@MainActor @Observable
public final class GroupRowBox {
    /// row is what the row shows.
    public internal(set) var row: GroupRow

    init(_ row: GroupRow) {
        self.row = row
    }
}

/// SidebarModel lays out the views of the sidebar as the sessions change. It follows the store, the
/// names of the tasks among what it holds, the folders, the manual order and the groups of chats,
/// builds a SidebarSnapshot off the main thread, the changes of a burst together,
/// then hands each list its ids and each row its own box, so a session whose agent works redraws
/// its row and nothing else. One timer writes the ages again every minute.
@MainActor @Observable
public final class SidebarModel {
    /// inProgress is the En cours view.
    public private(set) var inProgress: [TableListItem<String>] = []
    /// recents is the Récents view.
    public private(set) var recents: [TableListItem<String>] = []
    /// folders is the Folders view.
    public private(set) var folders: [TableListItem<String>] = []
    /// folderSessions are the sessions of each folder, by folder id.
    public private(set) var folderSessions: [String: [TableListItem<String>]] = [:]
    /// folderNames are the names of the folders, by id.
    public private(set) var folderNames: [String: String] = [:]
    /// folderOfSession is the folder of each session in one, by session id.
    public private(set) var folderOfSession: [String: String] = [:]
    /// executions are the ids of the rows of the executions the lists hold.
    public private(set) var executions: Set<String> = []
    /// isLaidOut says the views were laid out once since attach: until then, they list nothing.
    public private(set) var isLaidOut = false

    @ObservationIgnored private var sessionBoxes: [String: SessionRowBox] = [:]
    @ObservationIgnored private var folderBoxes: [String: FolderRowBox] = [:]
    @ObservationIgnored private var groupBoxes: [String: GroupRowBox] = [:]
    @ObservationIgnored private var executionBoxes: [String: ExecutionRowBox] = [:]
    @ObservationIgnored private var snapshot = SidebarSnapshot()
    @ObservationIgnored private var store: Store?
    @ObservationIgnored private var settings: SettingsModel?
    @ObservationIgnored private var navigation: Navigation?
    /// Whether a build of the views runs off the main thread: the changes that come meanwhile mark
    /// the views stale and wait for it.
    @ObservationIgnored private(set) var isBuilding = false
    @ObservationIgnored private var isStale = false
    @ObservationIgnored private var generation = 0
    /// The latest observation of the input: an earlier one, still armed, changes nothing.
    @ObservationIgnored private var registration = 0
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let build: @Sendable (SidebarInput) -> SidebarSnapshot

    /// SidebarModel writes the ages at the time now gives.
    public convenience init(now: @escaping @Sendable () -> Date = { .now }) {
        self.init(now: now, build: SidebarSnapshot.init)
    }

    /// SidebarModel lays the views out off the main thread with build, which the tests hold.
    init(now: @escaping @Sendable () -> Date, build: @escaping @Sendable (SidebarInput) -> SidebarSnapshot) {
        self.now = now
        self.build = build
    }

    /// sessionRow is the box of the row of the session id, nil when no list holds it.
    public func sessionRow(_ id: String) -> SessionRowBox? {
        sessionBoxes[id]
    }

    /// folderRow is the box of the row of the folder id, nil when no list holds it.
    public func folderRow(_ id: String) -> FolderRowBox? {
        folderBoxes[id]
    }

    /// groupRow is the box of the row of the group of chats the row id names, nil when no list holds
    /// it.
    public func groupRow(_ id: String) -> GroupRowBox? {
        groupBoxes[id]
    }

    /// executionRow is the box of the row of the execution the row id names, nil when no list holds it.
    public func executionRow(_ id: String) -> ExecutionRowBox? {
        executionBoxes[id]
    }

    /// openExecution is the task whose agents the view mode lists, nil for its own rows: the one navigation
    /// opened in it, while a list holds its row.
    func openExecution(in mode: SidebarMode, navigation: Navigation) -> String? {
        navigation.openExecutions[mode].flatMap { executions.contains(SidebarRowID.execution($0)) ? $0 : nil }
    }

    /// attach follows store, settings, whose folders it lists, and the groups of chats of navigation:
    /// it lays the views out at once, then again as they change, until detach.
    public func attach(store: Store, settings: SettingsModel, navigation: Navigation? = nil) {
        guard self.store !== store || self.settings !== settings || self.navigation !== navigation else { return }
        self.store = store
        self.settings = settings
        self.navigation = navigation
        generation += 1
        guard let input = observedInput() else { return }
        let next = SidebarSnapshot(input)
        apply(next, changes: next.changes(since: snapshot))
        startClock()
    }

    /// detach stops following the store.
    public func detach() {
        store = nil
        settings = nil
        navigation = nil
        isLaidOut = false
        generation += 1
        // A build still running belongs to the store left: the next attach starts afresh.
        isBuilding = false
        isStale = false
        clock?.cancel()
        clock = nil
    }

    /// observedInput reads the input of the views, and calls inputChanged at its first change.
    private func observedInput() -> SidebarInput? {
        guard let store, let settings else { return nil }
        registration += 1
        let registration = registration
        let navigation = navigation
        return withObservationTracking {
            let groups = navigation?.groups ?? ChatGroups()
            // The sessions of groups the store holds archived, a few at most: those it lists come
            // with the others.
            let groupSessions = groups.sessionIDs.sorted().compactMap { id in
                store.session(id).flatMap { $0.archived ? $0 : nil }
            }
            return SidebarInput(
                sessions: store.sessions(), gitStates: store.gitStates(), folders: settings.settings.folders,
                order: settings.settings.order, now: now(), groups: groups, groupSessions: groupSessions,
                tasks: TaskLookup(store.tasks))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.registration == registration else { return }
                self.inputChanged()
            }
        }
    }

    /// inputChanged builds the views again off the main thread; the changes that come meanwhile wait
    /// for it, then go together in the next build.
    private func inputChanged() {
        guard !isBuilding else {
            isStale = true
            return
        }
        guard let input = observedInput() else { return }
        isBuilding = true
        let generation = generation
        let previous = snapshot
        let build = build
        Task {
            let (built, changes) = await Task.detached(priority: .userInitiated) {
                let signpost = SidebarSignposts.signposter.beginInterval("BuildSidebar")
                defer { SidebarSignposts.signposter.endInterval("BuildSidebar", signpost) }
                let built = build(input)
                return (built, built.changes(since: previous))
            }.value
            // A build of a store left changes nothing, not even the state of the build of the next.
            guard self.generation == generation else { return }
            isBuilding = false
            apply(built, changes: changes)
            if isStale {
                isStale = false
                inputChanged()
            }
        }
    }

    /// apply hands the lists their ids and the rows that changed their boxes.
    private func apply(_ next: SidebarSnapshot, changes: SidebarChanges) {
        Self.update(&sessionBoxes, ids: changes.sessions, rows: next.rows, make: SessionRowBox.init) { $0.row = $1 }
        Self.update(&folderBoxes, ids: changes.folders, rows: next.folderRows, make: FolderRowBox.init) {
            $0.row = $1
        }
        Self.update(&groupBoxes, ids: changes.groups, rows: next.groupRows, make: GroupRowBox.init) { $0.row = $1 }
        Self.update(
            &executionBoxes, ids: changes.executions, rows: next.executionRows, make: ExecutionRowBox.init
        ) { $0.row = $1 }
        for list in changes.lists {
            switch list {
            case .inProgress: inProgress = next.inProgress
            case .recents: recents = next.recents
            case .folders: folders = next.folders
            case .folderSessions: folderSessions = next.folderSessions
            case .folderNames: folderNames = next.folderNames
            case .folderOfSession: folderOfSession = next.folderOfSession
            case .executions: executions = Set(next.executionRows.keys)
            }
        }
        snapshot = next
        if !isLaidOut { isLaidOut = true }
    }

    /// update gives the boxes of ids their rows, makes those missing and drops those of rows gone.
    private static func update<Row, Box>(
        _ boxes: inout [String: Box], ids: [String], rows: [String: Row], make: (Row) -> Box,
        set: (Box, Row) -> Void
    ) {
        for id in ids {
            guard let row = rows[id] else { continue }
            if let box = boxes[id] { set(box, row) } else { boxes[id] = make(row) }
        }
        if rows.count != boxes.count { boxes = boxes.filter { rows[$0.key] != nil } }
    }

    /// startClock writes the ages again at the start of every minute.
    private func startClock() {
        clock?.cancel()
        let now = now
        clock = Task { [weak self] in
            while !Task.isCancelled {
                let seconds = now().timeIntervalSinceReferenceDate
                let wait = 60 - seconds.truncatingRemainder(dividingBy: 60)
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.inputChanged()
            }
        }
    }
}

/// SidebarSignposts measures the work of the sidebar in Instruments and the performance tests: the
/// views laid out again off the main thread.
enum SidebarSignposts {
    static let signposter = OSSignposter(subsystem: "com.hubloo.app", category: "sidebar")
}
