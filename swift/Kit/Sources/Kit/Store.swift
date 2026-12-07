import Foundation
import Observation
import os

/// The Store holds what the app shows, across every machine: the sessions, their items, their live
/// state, and the state of each connection. The UI reads it and never writes it: the commands go to
/// the services, and the state changes only from their events, but for the messages pending.
@MainActor @Observable
public final class Store {
    struct Machine {
        let client: ServiceClient
        let connection: MachineConnection
        /// Tells this connection of the machine from those it replaced.
        let token: Int
    }

    /// The state of the connection of each machine, by machine id, observed as a whole: a view of
    /// one machine reads connectionState(of:), which a change of another machine leaves alone.
    public var connectionStates: [String: ConnectionState] { connectionEntries.observedAll() }
    @ObservationIgnored let connectionEntries = ObservedEntries<String, ConnectionState>()
    /// Why the stream of each machine that is not live last failed to open, by machine id.
    @ObservationIgnored let failureEntries = ObservedEntries<String, ConnectionFailure>()
    /// What each machine said of itself when it opened its stream, by machine id.
    public private(set) var machineInfo: [String: Hubloo_V1_Machine] = [:]

    // What the store holds of each session is observed entry by entry (ObservedEntries): a view of
    // one session is redrawn by the events of that session alone, and by the part of it it reads.
    @ObservationIgnored let sessionsByID = ObservedEntries<String, Hubloo_V1_Session>()
    /// The sessions not archived, the most recently changed first, kept in that order as they
    /// change: the lists read them without sorting thousands of sessions, most of them archived.
    var activeSessionList: [Hubloo_V1_Session] = []
    /// The session that answers for each machine, by machine id, and for any machine under "".
    @ObservationIgnored let latestSessionIDs = ObservedEntries<String, String>()
    @ObservationIgnored let machineOfSession = ObservedEntries<String, String>()
    /// The items held, by list: a session holds a list per scope it loaded.
    @ObservationIgnored let itemLists = ItemLists()
    @ObservationIgnored let listsWithOlderItems = ObservedSet<ItemList>()
    /// The text streamed per session past the text held of each item, by item id, and what the agent
    /// of each session does: apart, so the activity line is not redrawn by every token.
    @ObservationIgnored let liveText = ObservedEntries<String, [String: String]>()
    @ObservationIgnored let activities = ObservedEntries<String, Hubloo_V1_Activity>()
    @ObservationIgnored let pending = ObservedEntries<String, [PendingMessage]>()
    /// The images of the messages sent with images, as they were sent, by their identifier, until
    /// the agent takes them: a message waiting in the queue comes back to edit with them.
    @ObservationIgnored var imagesSent = ImagesSent()
    /// The identifiers of the messages whose send failed, which the conversation may hold anyway, by
    /// session.
    @ObservationIgnored var unsentMessages: [String: Set<String>] = [:]
    @ObservationIgnored let modulesBySession = ObservedEntries<String, [String: Hubloo_V1_ModuleState]>()
    @ObservationIgnored let gitBySession = ObservedEntries<String, Hubloo_V1_GitState>()
    /// The context window the agent of each session reported at the end of its last turn, in
    /// tokens, and the position of the item that told it.
    @ObservationIgnored let contextWindows = ObservedEntries<String, Int64>()
    @ObservationIgnored var contextWindowPositions: [String: Int64] = [:]
    var projectsByMachine: [String: [String: Hubloo_V1_Project]] = [:]
    var importSettingsByMachine: [String: Hubloo_V1_ImportSettings] = [:]
    var importProgressByMachine: [String: Hubloo_V1_ImportProgress] = [:]
    var toolsByMachine: [String: [Hubloo_V1_Tool]] = [:]
    @ObservationIgnored let liveSessionIDs = ObservedSet<String>()
    /// The menus of the composer the machines gave, by session and by folder. The composer asks for
    /// them rather than observe them: a menu that changes draws nothing until it is asked for.
    @ObservationIgnored var menus = ComposerMenus()
    /// The loads of the menus under way, which the requests that come meanwhile share.
    @ObservationIgnored var menuLoads: [String: Task<Void, Never>] = [:]
    /// The clock that tells how old the menus kept are; the tests move it.
    @ObservationIgnored public var menuClock: @MainActor () -> Date = SystemClock.now

    @ObservationIgnored var machines: [String: Machine] = [:]
    @ObservationIgnored private var lastToken = 0
    @ObservationIgnored var cursors: [String: Int64] = [:]
    /// The text streamed per session, by item id, placed in the text of each item; liveText shows
    /// it once per frame.
    @ObservationIgnored var liveSpans: [String: [String: LiveSpan]] = [:]
    /// The items whose span changed since liveText last showed them, by session.
    @ObservationIgnored var changedSpans: [String: Set<String>] = [:]
    @ObservationIgnored private var bufferedActivity: [String: Hubloo_V1_Activity] = [:]
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    /// The ids of the items the events changed per list whose latest page is loading.
    @ObservationIgnored var loadingLatest: [ItemList: Set<String>] = [:]
    @ObservationIgnored var loadingOlder: Set<ItemList> = []
    /// The position the next older page of each list ends before: the oldest item read, of any
    /// agent; the oldest item held when missing.
    @ObservationIgnored var olderBefore: [ItemList: Int64] = [:]
    @ObservationIgnored private let flushInterval: Duration
    @ObservationIgnored let sleep: MachineConnection.Sleep
    @ObservationIgnored let makeID: @Sendable () -> String
    @ObservationIgnored let cache: (any Cache)?
    /// Where the assets of the cards are kept; nil fetches them each time.
    @ObservationIgnored let assets: AssetStore?
    @ObservationIgnored let cacheInterval: Duration
    @ObservationIgnored var identities: [String: String] = [:]
    @ObservationIgnored var cacheDirt = CacheDirt()
    @ObservationIgnored var cacheTask: Task<Void, Never>?
    @ObservationIgnored var lastCacheWrite: Task<Void, Never>?
    @ObservationIgnored var openedAt: [String: Date] = [:]
    /// The cursor of the Hello of each machine: the events after it happen now, those up to it are
    /// replayed.
    @ObservationIgnored var liveAfter: [String: Int64] = [:]
    @ObservationIgnored var changeObservers: [Int: AsyncStream<SessionChange>.Continuation] = [:]
    @ObservationIgnored var lastObserver = 0
    @ObservationIgnored var importRequests: [String: String] = [:]
    @ObservationIgnored var importPolls: [String: ImportPoll] = [:]
    @ObservationIgnored let importPollInterval: Duration
    /// The machine whose service found each session of the last search, which an archived session
    /// opened from a hit is read from.
    @ObservationIgnored var foundOn: [String: String] = [:]
    /// The sequence of the last git event of each session: an answer of the service read before it
    /// keeps the git state the event brought.
    @ObservationIgnored var gitEventSeqs: [String: Int64] = [:]
    /// What the connections handed over and the store has not applied yet.
    @ObservationIgnored let inbox = UpdateInbox()
    /// The time between two batches of updates: a frame of the display.
    @ObservationIgnored var batchInterval: Duration { flushInterval }
    /// When the last batch was applied; nil before the first.
    @ObservationIgnored var lastDrain: ContinuousClock.Instant?

    /// Creates a store holding snapshot, writing what changes to cache at most every
    /// cacheInterval. The updates of the connections are applied in batches, at most every
    /// flushInterval, a frame of the display, and the live text shown with them; the progress of an
    /// import is read every importPollInterval while it runs; the assets of the cards are kept in
    /// assets. sleep and makeID are replaced by the tests.
    public init(
        snapshot: StoreSnapshot = StoreSnapshot(), cache: (any Cache)? = nil, cacheInterval: Duration = .seconds(1),
        flushInterval: Duration = .milliseconds(16), importPollInterval: Duration = .seconds(1),
        sleep: @escaping MachineConnection.Sleep = SystemClock.sleep,
        makeID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }, assets: AssetStore? = nil
    ) {
        self.cache = cache
        self.assets = assets
        self.cacheInterval = cacheInterval
        self.flushInterval = flushInterval
        self.importPollInterval = importPollInterval
        self.sleep = sleep
        self.makeID = makeID
        hold(snapshot)
    }

    /// Keeps the store in sync with the machine machineID, reached through client and transport,
    /// from the cursor of the snapshot, or from a reload when the service is not the one of the
    /// snapshot.
    public func connect(
        machine machineID: String, client: ServiceClient, transport: any StreamTransport,
        policy: SyncPolicy = SyncPolicy()
    ) async {
        await disconnect(machine: machineID, keepingState: true)
        lastToken += 1
        let token = lastToken
        let connection = MachineConnection(
            client: client, transport: transport, lastSeq: cursors[machineID] ?? 0,
            identity: identities[machineID] ?? "", policy: policy, sleep: sleep,
            fingerprint: { [weak self] in await self?.sessionsDigest(of: machineID) },
            onUpdate: handler(for: machineID, token: token)
        )
        machines[machineID] = Machine(client: client, connection: connection, token: token)
        await connection.start()
    }

    /// Stops following the machine machineID and forgets what it showed, in the cache too.
    public func disconnect(machine machineID: String) async {
        await disconnect(machine: machineID, keepingState: false)
    }

    private func disconnect(machine machineID: String, keepingState: Bool) async {
        if let machine = machines.removeValue(forKey: machineID) {
            await machine.connection.stop()
        }
        stopFollowingImport(of: machineID)
        guard !keepingState else {
            if connectionEntries[machineID] != nil { connectionEntries[machineID] = .offline }
            return
        }
        connectionEntries[machineID] = nil
        failureEntries[machineID] = nil
        machineInfo[machineID] = nil
        cursors[machineID] = nil
        identities[machineID] = nil
        projectsByMachine[machineID] = nil
        liveAfter[machineID] = nil
        forgetImport(of: machineID)
        toolsByMachine[machineID] = nil
        for (sessionID, owner) in machineOfSession where owner == machineID {
            forget(sessionID)
        }
        menus.forget(machineID: machineID)
        markForgotten(machineID)
        forgetAssets(of: machineID)
    }

    /// Applies what the connection of the machine machineID handed over.
    func apply(_ update: SyncUpdate, from machineID: String) {
        switch update {
        case .state(let state):
            connectionEntries[machineID] = state
            if state == .live { failureEntries[machineID] = nil }
        case .failure(let failure):
            failureEntries[machineID] = failure
        case .hello(let hello):
            liveAfter[machineID] = hello.cursor
            guard hello.hasMachine else { return }
            machineInfo[machineID] = hello.machine
            noteIdentity(hello.machine.id, of: machineID)
        case .reload(let sessions, let cursor):
            reload(sessions, cursor: cursor, from: machineID)
        case .event(let event):
            apply(event, from: machineID)
        case .live(let live):
            apply(live)
        }
    }

    /// Applies session as the machine machineID describes it. An answer of the service carries the
    /// git state of the session, which the stream sends apart as git events: it is kept as they are,
    /// so the sidebar places the session before any of them, unless a git event came after
    /// gitReadAfter, the cursor of the machine when the answer was asked; nil keeps it only for a
    /// session no git event placed yet.
    func apply(_ answered: Hubloo_V1_Session, from machineID: String, live: Bool, gitReadAfter: Int64? = nil) {
        var session = answered
        session.clearGit()
        let previous = sessionsByID[session.id]
        sessionsByID[session.id] = session
        forgetContextWindow(between: previous, and: session)
        reindex(previous: previous, current: session)
        machineOfSession[session.id] = machineID
        markCache(machineID) { $0.sessions.insert(session.id) }
        keepGit(of: answered, readAfter: gitReadAfter)
        if session.state != .working && session.state != .starting {
            bufferedActivity[session.id] = nil
            activities.removeValue(forKey: session.id)
        }
        publish(SessionChange(machineID: machineID, previous: previous, current: session, live: live))
    }

    /// Applies an item of an event to the lists held that hold it: every agent's, and its own agent's.
    /// A new item before the window of a list with older items left stays out of it: the page before
    /// the window ends before the oldest item read, so the items in between would never be read. An
    /// item after it is applied, even before the oldest item held, which the page will not bring.
    func apply(_ item: Hubloo_V1_Item) {
        settleLiveText(of: item)
        reconcile(item)
        keepContextWindow(of: item)
        for scope in ItemScope.lists(holding: item) {
            let list = ItemList(sessionID: item.sessionID, scope: scope)
            guard itemLists[list] != nil else { continue }
            if listsWithOlderItems.contains(list),
                let oldest = olderBefore[list] ?? itemLists[list]?.first?.position, item.position < oldest
            {
                continue
            }
            loadingLatest[list]?.insert(item.id)
            itemLists.upsert(item, in: list)
            if list == cachedList(of: item.sessionID) { markItem(item) }
        }
    }

    func forget(_ sessionID: String) {
        if let previous = sessionsByID[sessionID], let machineID = machineOfSession[sessionID] {
            publish(SessionChange(machineID: machineID, previous: previous, current: nil, live: false))
        }
        markRemoved(sessionID)
        openedAt[sessionID] = nil
        let previous = sessionsByID.removeValue(forKey: sessionID)
        reindex(previous: previous, current: nil)
        liveSessionIDs.remove(sessionID)
        machineOfSession[sessionID] = nil
        unsentMessages[sessionID] = nil
        for list in itemLists.keys where list.sessionID == sessionID {
            itemLists[list] = nil
            listsWithOlderItems.remove(list)
            olderBefore[list] = nil
        }
        liveText[sessionID] = nil
        liveSpans[sessionID] = nil
        changedSpans[sessionID] = nil
        activities[sessionID] = nil
        pending[sessionID] = nil
        modulesBySession[sessionID] = nil
        menus.forget(sessionID: sessionID)
        gitBySession[sessionID] = nil
        gitEventSeqs[sessionID] = nil
        contextWindows[sessionID] = nil
        contextWindowPositions[sessionID] = nil
        bufferedActivity[sessionID] = nil
    }

    private func apply(_ live: Hubloo_V1_LiveEvent) {
        switch live.change {
        case .textDelta(let delta):
            guard take(delta, of: live.sessionID) else { return }
        case .activity(let activity):
            bufferedActivity[live.sessionID] = activity
        case nil:
            return
        }
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        let sleep = sleep
        let interval = flushInterval
        flushTask = Task { [weak self] in
            guard (try? await sleep(interval)) != nil else { return }
            self?.flushLive()
        }
    }

    /// Shows the live text buffered now rather than at the end of the wait: a batch of updates shows
    /// the text it brought in the same pass.
    func flushLiveNow() {
        guard let flushTask else { return }
        flushTask.cancel()
        flushLive()
    }

    /// Shows the live text and activities buffered since the last flush, in one change.
    func flushLive() {
        flushTask = nil
        guard !changedSpans.isEmpty || !bufferedActivity.isEmpty else { return }
        let signpost = StoreSignposts.signposter.beginInterval("ApplyLiveText")
        defer { StoreSignposts.signposter.endInterval("ApplyLiveText", signpost) }
        for (sessionID, itemIDs) in changedSpans {
            // The text of a session the store does not hold shows nowhere.
            guard sessionsByID[sessionID] != nil else {
                liveSpans[sessionID] = nil
                continue
            }
            for itemID in itemIDs {
                showLiveText(liveSpans[sessionID]?[itemID]?.shown, of: itemID, in: sessionID)
            }
        }
        for (sessionID, activity) in bufferedActivity where sessionsByID[sessionID] != nil {
            if activities[sessionID] != activity { activities[sessionID] = activity }
        }
        changedSpans = [:]
        bufferedActivity = [:]
    }
}

/// StoreSignposts measures the work of the store in Instruments and the performance tests: the live
/// text shown at each flush.
enum StoreSignposts {
    static let signposter = OSSignposter(subsystem: "com.hubloo.app", category: "store")
}

/// What the UI reads of the sessions. A read of one session observes that session alone, and only
/// the part of it read.
extension Store {
    /// The sessions of every machine, the most recently changed first; the archived ones only when
    /// asked.
    public func sessions(includeArchived: Bool = false) -> [Hubloo_V1_Session] {
        guard includeArchived else { return activeSessionList }
        return sessionsByID.observedAll().values
            .sorted(by: Self.isListedBefore)
    }

    /// The session sessionID.
    public func session(_ sessionID: String) -> Hubloo_V1_Session? {
        sessionsByID.observed(sessionID)
    }

    /// The machine the session sessionID runs on.
    public func machine(of sessionID: String) -> String? {
        machineOfSession.observed(sessionID)
    }

    /// The loaded items of a session in scope, by position; nil until loadItems(for:scope:).
    public func items(for sessionID: String, scope: ItemScope = .all) -> [Hubloo_V1_Item]? {
        itemLists.observed(ItemList(sessionID: sessionID, scope: scope))
    }

    /// The items of the session's own agent the store holds, by position: its `.main` list, or until
    /// that one loads, those of its list of every agent, which a cache written before the store paged
    /// by agent may hold; empty when it holds neither.
    public func ownItems(of sessionID: String) -> [Hubloo_V1_Item] {
        if let items = items(for: sessionID, scope: .main) { return items }
        return items(for: sessionID)?.filter { $0.agentID.isEmpty } ?? []
    }

    /// Whether older items of a session in scope remain on the service.
    public func hasOlderItems(for sessionID: String, scope: ItemScope = .all) -> Bool {
        listsWithOlderItems.observedContains(ItemList(sessionID: sessionID, scope: scope))
    }

    /// The messages of the user the service has not reflected yet, in the order they were sent.
    public func pendingMessages(for sessionID: String) -> [PendingMessage] {
        pending.observed(sessionID) ?? []
    }

    /// The live state of a session. A view reading it is redrawn by the changes of that session only.
    public func liveState(for sessionID: String) -> LiveState {
        LiveState(activity: activities.observed(sessionID), text: liveText.observed(sessionID) ?? [:])
    }

    /// What the agent of a session does, when the service said. A view reading it is redrawn when
    /// the activity changes, not by the text streamed.
    public func activity(for sessionID: String) -> Hubloo_V1_Activity? {
        activities.observed(sessionID)
    }

    /// The number of sessions whose live state is held, for the tests.
    var liveSessionCount: Int { Set(liveText.keys).union(activities.keys).count }
}
