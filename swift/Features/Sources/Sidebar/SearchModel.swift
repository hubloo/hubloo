import DesignSystem
import FeatureCore
import Foundation
import Kit
import Observation

/// SearchHitRow is a row of the results of the search.
public struct SearchHitRow: Identifiable, Hashable, Sendable {
    /// Target is what the row opens.
    public enum Target: Hashable, Sendable {
        /// A session, by id.
        case session(String)
        /// A folder of the user, by id.
        case folder(String)
    }

    public let id: String
    /// target is what a click opens.
    public let target: Target
    /// title is the first line of the row.
    public let title: String
    /// detail is the grey line, the words of the query highlighted.
    public let detail: [HighlightedSpan]
}

/// SearchResults are the hits of a query, in the three groups of the search view.
public struct SearchResults: Equatable, Sendable {
    /// sessions are the sessions whose title matches.
    public var sessions: [SearchHitRow] = []
    /// conversations are the passages of the conversations that match.
    public var conversations: [SearchHitRow] = []
    /// folders are the folders of the user whose name or path matches.
    public var folders: [SearchHitRow] = []

    public init() {}

    /// rows are every row, in the order of the view, for the arrow keys.
    public var rows: [SearchHitRow] { sessions + conversations + folders }

    /// isEmpty says no group has a row.
    public var isEmpty: Bool { rows.isEmpty }

    /// headerPrefix starts the id of the title of a group in items.
    static let headerPrefix = "header/"

    /// items are the rows of the list of the hits: each group with a row under its title. The shape
    /// of a title is 0, of a hit with a detail line 1, of a hit without 2.
    public var items: [TableListItem<String>] {
        [(Group.sessions, sessions), (Group.conversations, conversations), (Group.folders, folders)]
            .filter { !$0.1.isEmpty }
            .flatMap { group, rows in
                [TableListItem(id: Self.headerPrefix + group.rawValue, shape: 0)]
                    + rows.map { TableListItem(id: $0.id, shape: $0.detail.isEmpty ? 2 : 1) }
            }
    }

    /// title is the title of the group of the item id, in the language of the app, nil for a hit.
    public static func title(ofItem id: String) -> String? {
        guard id.hasPrefix(headerPrefix) else { return nil }
        return Group(rawValue: String(id.dropFirst(headerPrefix.count)))?.title
    }

    /// Group is a group of the hits. Its raw value names it in the ids of the items, so an id does
    /// not change with the language.
    enum Group: String {
        case sessions, conversations, folders

        /// title is the title the list shows above the group.
        var title: String {
            switch self {
            case .sessions: String(localized: "Sessions", bundle: #bundle)
            case .conversations: String(localized: "In conversations", bundle: #bundle)
            case .folders: String(localized: "Folders", bundle: #bundle)
            }
        }
    }

    /// title is the title of the conversation a hit leads to: the one the hit gives the session it is
    /// in, or that of the session held, where the hit is in a sub-agent or the title one to translate.
    private static func title(of held: Hubloo_V1_Session?, hit sessionID: String, titled title: String) -> String {
        guard let held, held.id != sessionID || held.taskRole == .orchestrator else { return title }
        return held.shownTitle
    }

    /// grouping sorts the hits of the services into their groups, the best first, and adds the
    /// folders of the list of lookup whose name, or a path relative to home, holds every word of
    /// query, each shown at its path on the first of machineIDs that has one. A hit leads to the conversation of a session, never to a sub-agent: the hit of a
    /// sub-agent session leads to the session it belongs to, and is left out when the store does
    /// not hold that one. A session found twice shows once.
    public static func grouping(
        _ hits: [SearchResult], query: String, sessions: [Hubloo_V1_Session], now: Date,
        lookup: FolderLookup = FolderLookup(), tasks: TaskLookup = TaskLookup(), machineIDs: [String] = [],
        home: String = NSHomeDirectory()
    ) -> SearchResults {
        let known = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var results = SearchResults()
        var seenSessions: Set<String> = []
        for result in hits {
            let hit = result.hit
            switch hit.target {
            case .session(let session):
                guard let target = conversation(of: session.sessionID, known: known),
                    seenSessions.insert(target).inserted
                else { continue }
                let title = title(of: known[target], hit: session.sessionID, titled: session.title)
                let place = [
                    known[target].flatMap { SessionPresentation.place(of: $0, lookup: lookup, tasks: tasks) },
                    Format.age(of: hit.time.date, now: now),
                ]
                results.sessions.append(
                    SearchHitRow(
                        id: "session/\(target)", target: .session(target),
                        title: title.isEmpty ? SessionPresentation.untitled : title,
                        detail: [HighlightedSpan(place.compactMap(\.self).joined(separator: " · "))]))
            case .item(let item):
                guard let target = conversation(of: item.sessionID, known: known) else { continue }
                let title = title(of: known[target], hit: item.sessionID, titled: item.sessionTitle)
                results.conversations.append(
                    SearchHitRow(
                        id: "item/\(item.itemID)", target: .session(target),
                        title: title.isEmpty ? SessionPresentation.untitled : title,
                        detail: quoted(item.snippet)))
            case nil:
                continue
            }
        }
        let words = normalized(query).split(separator: " ").map(String.init)
        results.folders = lookup.folders.folders
            .filter { folder in
                let paths = folder.paths.values.map { relativePath($0, home: home) }
                let haystack = normalized(([folder.name] + paths).joined(separator: " "))
                return !words.isEmpty && words.allSatisfy { haystack.contains($0) }
            }
            .map { folder in
                let path =
                    machineIDs.lazy.compactMap { folder.paths[$0] }.first ?? folder.paths.values.sorted().first ?? ""
                return SearchHitRow(
                    id: "folder/\(folder.id)", target: .folder(folder.id), title: folder.name,
                    detail: [HighlightedSpan(PathDisplay.abbreviated(path, home: home))])
            }
        return results
    }

    /// conversation is the session whose conversation shows the session sessionID: the session
    /// itself, or for a sub-agent the session it belongs to, up to the top. A session the store does
    /// not hold, as an archived one, is taken as it is; a sub-agent whose session it does not hold
    /// has none.
    static func conversation(of sessionID: String, known: [String: Hubloo_V1_Session]) -> String? {
        var id = sessionID
        var seen: Set<String> = [id]
        while let parent = known[id]?.parentSessionID, !parent.isEmpty {
            guard known[parent] != nil, seen.insert(parent).inserted else { return nil }
            id = parent
        }
        return id
    }

    /// relativePath is path without the home folder in front, so the words of the home itself, the
    /// login of the user, match nothing.
    static func relativePath(_ path: String, home: String) -> String {
        let abbreviated = PathDisplay.abbreviated(path, home: home)
        guard abbreviated.hasPrefix("~") else { return path }
        return String(abbreviated.dropFirst().drop { $0 == "/" })
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func quoted(_ snippet: [Hubloo_V1_SnippetSpan]) -> [HighlightedSpan] {
        guard !snippet.isEmpty else { return [] }
        // The quotation marks of the language of the app: “ ” in English, « » in French.
        return [HighlightedSpan(String(localized: "“", bundle: #bundle))]
            + snippet.map { HighlightedSpan($0.text, isMatch: $0.match) }
            + [HighlightedSpan(String(localized: "”", bundle: #bundle))]
    }
}

/// SearchModel runs the search of the sidebar as the user types: it waits for a short pause, asks
/// every machine, and keeps the hits of the latest query only. Only the field reads the query: a
/// key changes nothing else the view shows until the hits of the search land.
@MainActor @Observable
public final class SearchModel {
    /// query is the text of the field; a change searches it again once attached to a store.
    public var query = "" {
        didSet {
            guard query != oldValue else { return }
            updateHint()
            schedule()
        }
    }
    /// searchedQuery is the query results answer, behind query while a search runs.
    public private(set) var searchedQuery = ""
    /// failed says the last query reached no machine.
    public private(set) var failed = false
    /// hint is the line the view shows while it has no hit: none while a newer query than the one
    /// answered is still running, so "Aucun résultat" never speaks of a query already replaced. It
    /// changes as the query empties or a search answers, not at each key.
    public private(set) var hint: SidebarHint?
    /// selectedRowID is the row the arrow keys point to.
    public var selectedRowID: SearchHitRow.ID?
    /// items are the rows of the list of the hits, titles of the groups included.
    public private(set) var items: [TableListItem<String>] = []

    private var rowsByID: [SearchHitRow.ID: SearchHitRow] = [:]

    /// results are the hits of the query, empty while it is empty.
    public private(set) var results = SearchResults() {
        didSet {
            items = results.items
            rowsByID = Dictionary(results.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private let now: @Sendable () -> Date
    /// The store a change of the query searches, while the view shows.
    @ObservationIgnored private weak var store: Store?
    /// The settings whose folders the search finds.
    @ObservationIgnored private weak var settings: SettingsModel?
    /// The search of the latest query, which a newer one cancels.
    @ObservationIgnored private var search: Task<Void, Never>?

    /// SearchModel waits pause after the last keystroke before it searches.
    public init(pause: Duration = .milliseconds(180), now: @escaping @Sendable () -> Date = { .now }) {
        self.pause = pause
        self.now = now
    }

    /// attach searches the query in store, and the folders of settings, as it changes, from now on.
    public func attach(to store: Store, settings: SettingsModel? = nil) {
        self.store = store
        self.settings = settings
        schedule()
    }

    /// detach stops searching: the search under way is cancelled.
    public func detach() {
        search?.cancel()
        search = nil
        store = nil
        settings = nil
    }

    /// schedule cancels the search under way and starts one of the current query.
    private func schedule() {
        search?.cancel()
        guard let store else { return }
        search = Task { [weak self] in await self?.run(in: store) }
    }

    /// searched returns once the search of the latest query is over.
    func searched() async {
        await search?.value
    }

    /// run searches the current query in store after the pause, showing the hits of each machine as
    /// it answers, so one out of reach holds back none of the others; a change of the query runs it
    /// again, cancelling the search before.
    public func run(in store: Store) async {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            land(SearchResults(), for: "", failed: false)
            return
        }
        do {
            try await Task.sleep(for: pause)
            for try await found in store.search(query) {
                try Task.checkCancellation()
                let hits = found.filter { !Self.isSmallChat($0.hit, in: store) }
                let sessions = store.sessions()
                let tasks = TaskLookup(store.tasks)
                let folders = settings?.settings.folders ?? FolderList()
                let machineIDs = settings?.settings.machines.map(\.id) ?? []
                let lookup = FolderLookup(store: store, folders: folders, sessions: sessions)
                let now = now()
                // The hits are grouped off the main thread: the places of the sessions walk them all.
                let grouped = await Task.detached(priority: .userInitiated) {
                    SearchResults.grouping(
                        hits, query: query, sessions: sessions, now: now, lookup: lookup, tasks: tasks,
                        machineIDs: machineIDs)
                }.value
                try Task.checkCancellation()
                land(grouped, for: query, failed: false)
            }
        } catch is CancellationError {
            return
        } catch {
            land(SearchResults(), for: query, failed: true)
        }
    }

    /// isSmallChat says a hit is in the small chat of a task, which shows beside the page of its task
    /// alone.
    private static func isSmallChat(_ hit: Hubloo_V1_SearchHit, in store: Store) -> Bool {
        let sessionID =
            switch hit.target {
            case .session(let session): session.sessionID
            case .item(let item): item.sessionID
            case nil: ""
            }
        return store.session(sessionID)?.taskRole == .panel
    }

    /// land shows the results of query, writing only what changed: the views reading a value
    /// that stays the same are not drawn again.
    private func land(_ results: SearchResults, for query: String, failed: Bool) {
        if results != self.results { self.results = results }
        if query != searchedQuery { searchedQuery = query }
        if failed != self.failed { self.failed = failed }
        if !results.rows.contains(where: { $0.id == selectedRowID }) {
            let first = results.rows.first?.id
            if first != selectedRowID { selectedRowID = first }
        }
        updateHint()
    }

    /// updateHint follows the query typed and the one answered, writing the hint only when it
    /// changes.
    private func updateHint() {
        let typed = query.trimmingCharacters(in: .whitespaces)
        let hint =
            !typed.isEmpty && typed != searchedQuery
            ? nil : SidebarHint.hint(for: .search, query: searchedQuery, failed: failed)
        if hint != self.hint { self.hint = hint }
    }

    /// moveSelection points the arrow keys to the row before or after the selected one.
    public func moveSelection(_ direction: Navigation.Direction) {
        let ids = results.rows.map(\.id)
        selectedRowID = Navigation.adjacent(to: selectedRowID, in: ids, direction)
    }

    /// selectedRow is the row the return key opens.
    public var selectedRow: SearchHitRow? {
        selectedRowID.flatMap { row($0) }
    }

    /// open selects row and opens it in navigation: a session on the conversation of its own agent,
    /// even when the chat of one of its sub-agents is open, or a folder in the Folders view.
    public func open(_ row: SearchHitRow?, in navigation: Navigation) {
        guard let row else { return }
        selectedRowID = row.id
        switch row.target {
        case .session(let sessionID):
            navigation.openMainChat(sessionID)
        case .folder(let folderID):
            navigation.openFolder = folderID
            navigation.sidebarMode = .folders
        }
    }

    /// row is the hit id of the results.
    public func row(_ id: SearchHitRow.ID) -> SearchHitRow? {
        rowsByID[id]
    }
}
