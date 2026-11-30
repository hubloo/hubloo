import Foundation
import Observation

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

    /// The state of the connection of each machine, by machine id.
    public private(set) var connectionStates: [String: ConnectionState] = [:]
    /// What each machine said of itself when it opened its stream, by machine id.
    public private(set) var machineInfo: [String: Hubloo_V1_Machine] = [:]

    private var sessionsByID: [String: Hubloo_V1_Session] = [:]
    var machineOfSession: [String: String] = [:]
    var itemsBySession: [String: [Hubloo_V1_Item]] = [:]
    var sessionsWithOlderItems: Set<String> = []
    private var liveStates: [String: LiveState] = [:]
    var pending: [String: [PendingMessage]] = [:]

    @ObservationIgnored var machines: [String: Machine] = [:]
    @ObservationIgnored private var lastToken = 0
    @ObservationIgnored private var cursors: [String: Int64] = [:]
    @ObservationIgnored private var bufferedText: [String: [String: String]] = [:]
    @ObservationIgnored private var bufferedActivity: [String: Hubloo_V1_Activity] = [:]
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored var loadingLatest: [String: Set<String>] = [:]
    @ObservationIgnored var loadingOlder: Set<String> = []
    @ObservationIgnored private let flushInterval: Duration
    @ObservationIgnored private let sleep: MachineConnection.Sleep
    @ObservationIgnored let makeID: @Sendable () -> String

    /// Creates a store holding snapshot. The live text is shown at most every flushInterval, a frame
    /// of the display; sleep and makeID are replaced by the tests.
    public init(
        snapshot: StoreSnapshot = StoreSnapshot(), flushInterval: Duration = .milliseconds(16),
        sleep: @escaping MachineConnection.Sleep = { try await Task.sleep(for: $0) },
        makeID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.flushInterval = flushInterval
        self.sleep = sleep
        self.makeID = makeID
        for (machineID, machine) in snapshot.machines {
            cursors[machineID] = machine.cursor
            for session in machine.sessions {
                sessionsByID[session.id] = session
                machineOfSession[session.id] = machineID
            }
            for (sessionID, items) in machine.items where sessionsByID[sessionID] != nil {
                itemsBySession[sessionID] = items.sorted { $0.position < $1.position }
            }
            sessionsWithOlderItems.formUnion(machine.sessionsWithOlderItems)
        }
    }

    /// Keeps the store in sync with the machine machineID, reached through client and transport,
    /// from the cursor of the snapshot.
    public func connect(
        machine machineID: String, client: ServiceClient, transport: any StreamTransport,
        policy: SyncPolicy = SyncPolicy()
    ) async {
        await disconnect(machine: machineID, keepingState: true)
        lastToken += 1
        let token = lastToken
        let connection = MachineConnection(
            client: client, transport: transport, lastSeq: cursors[machineID] ?? 0, policy: policy, sleep: sleep
        ) { [weak self] update in
            await self?.apply(update, from: machineID, token: token)
        }
        machines[machineID] = Machine(client: client, connection: connection, token: token)
        await connection.start()
    }

    /// Stops following the machine machineID and forgets what it showed.
    public func disconnect(machine machineID: String) async {
        await disconnect(machine: machineID, keepingState: false)
    }

    /// Reconnects every machine right away: the app calls it when the network comes back, on wake
    /// and in the foreground.
    public func reconnectNow() async {
        for machine in machines.values {
            await machine.connection.reconnectNow()
        }
    }

    /// The state of the connection of the machine machineID.
    public func connectionState(of machineID: String) -> ConnectionState {
        connectionStates[machineID] ?? .offline
    }

    /// What the store holds, for a cache to save.
    public func snapshot() -> StoreSnapshot {
        var snapshot = StoreSnapshot()
        for (machineID, cursor) in cursors {
            snapshot.machines[machineID] = StoreSnapshot.MachineSnapshot(cursor: cursor)
        }
        for (sessionID, session) in sessionsByID {
            guard let machineID = machineOfSession[sessionID] else { continue }
            snapshot.machines[machineID, default: StoreSnapshot.MachineSnapshot()].sessions.append(session)
            if let items = itemsBySession[sessionID] {
                snapshot.machines[machineID]?.items[sessionID] = items
            }
            if sessionsWithOlderItems.contains(sessionID) {
                snapshot.machines[machineID]?.sessionsWithOlderItems.insert(sessionID)
            }
        }
        return snapshot
    }

    private func disconnect(machine machineID: String, keepingState: Bool) async {
        if let machine = machines.removeValue(forKey: machineID) {
            await machine.connection.stop()
        }
        guard !keepingState else {
            if connectionStates[machineID] != nil { connectionStates[machineID] = .offline }
            return
        }
        connectionStates[machineID] = nil
        machineInfo[machineID] = nil
        cursors[machineID] = nil
        for (sessionID, owner) in machineOfSession where owner == machineID {
            forget(sessionID)
        }
    }

    /// The sessions of every machine, the most recently changed first; the archived ones only when
    /// asked.
    public func sessions(includeArchived: Bool = false) -> [Hubloo_V1_Session] {
        sessionsByID.values
            .filter { includeArchived || !$0.archived }
            .sorted { lhs, rhs in
                let left = lhs.updateTime
                let right = rhs.updateTime
                if left != right {
                    return (left.seconds, left.nanos) > (right.seconds, right.nanos)
                }
                return lhs.id < rhs.id
            }
    }

    /// The session sessionID.
    public func session(_ sessionID: String) -> Hubloo_V1_Session? {
        sessionsByID[sessionID]
    }

    /// The machine the session sessionID runs on.
    public func machine(of sessionID: String) -> String? {
        machineOfSession[sessionID]
    }

    /// The loaded items of a session, by position; nil until loadItems(for:).
    public func items(for sessionID: String) -> [Hubloo_V1_Item]? {
        itemsBySession[sessionID]
    }

    /// Whether older items of a session remain on the service.
    public func hasOlderItems(for sessionID: String) -> Bool {
        sessionsWithOlderItems.contains(sessionID)
    }

    /// The messages of the user the service has not reflected yet, in the order they were sent.
    public func pendingMessages(for sessionID: String) -> [PendingMessage] {
        pending[sessionID] ?? []
    }

    /// The live state of a session.
    public func liveState(for sessionID: String) -> LiveState {
        liveStates[sessionID] ?? LiveState()
    }

    /// Applies what a connection handed over, unless it is no longer the connection of its machine:
    /// a machine disconnected or connected again shows nothing of the connection it dropped.
    private func apply(_ update: SyncUpdate, from machineID: String, token: Int) {
        guard machines[machineID]?.token == token else { return }
        apply(update, from: machineID)
    }

    /// Applies what the connection of the machine machineID handed over.
    func apply(_ update: SyncUpdate, from machineID: String) {
        switch update {
        case .state(let state):
            connectionStates[machineID] = state
        case .hello(let hello):
            if hello.hasMachine { machineInfo[machineID] = hello.machine }
        case .reload(let sessions, let cursor):
            reload(sessions, cursor: cursor, from: machineID)
        case .event(let event):
            cursors[machineID] = event.seq
            switch event.change {
            case .session(let session):
                apply(session, from: machineID)
            case .item(let item):
                apply(item)
            case .module, nil:
                break
            }
        case .live(let live):
            apply(live)
        }
    }

    private func reload(_ sessions: [Hubloo_V1_Session], cursor: Int64, from machineID: String) {
        let kept = Set(sessions.map(\.id))
        for (sessionID, owner) in machineOfSession where owner == machineID && !kept.contains(sessionID) {
            forget(sessionID)
        }
        for session in sessions {
            apply(session, from: machineID)
        }
        cursors[machineID] = cursor
        // The events missed may have changed the items held: their latest page is read again.
        for sessionID in itemsBySession.keys where kept.contains(sessionID) {
            Task { try? await self.loadItems(for: sessionID) }
        }
    }

    private func apply(_ session: Hubloo_V1_Session, from machineID: String) {
        sessionsByID[session.id] = session
        machineOfSession[session.id] = machineID
        if session.state != .working && session.state != .starting {
            bufferedActivity[session.id] = nil
            liveStates[session.id]?.activity = nil
        }
    }

    private func apply(_ item: Hubloo_V1_Item) {
        dropLiveText(of: item)
        reconcile(item)
        guard itemsBySession[item.sessionID] != nil else { return }
        loadingLatest[item.sessionID]?.insert(item.id)
        itemsBySession[item.sessionID, default: []].upsert(item)
    }

    /// Drops the live text of item: the durable item holds the text streamed so far.
    func dropLiveText(of item: Hubloo_V1_Item) {
        bufferedText[item.sessionID]?[item.id] = nil
        liveStates[item.sessionID]?.text[item.id] = nil
    }

    /// Drops the pending message an item of the user reflects.
    func reconcile(_ item: Hubloo_V1_Item) {
        guard case .userMessage(let message) = item.content, !message.clientMessageID.isEmpty else { return }
        removePending(message.clientMessageID, in: item.sessionID)
    }

    func removePending(_ clientMessageID: String, in sessionID: String) {
        guard let index = pending[sessionID]?.firstIndex(where: { $0.clientMessageID == clientMessageID }) else {
            return
        }
        pending[sessionID]?.remove(at: index)
        if pending[sessionID]?.isEmpty == true { pending[sessionID] = nil }
    }

    private func forget(_ sessionID: String) {
        sessionsByID[sessionID] = nil
        machineOfSession[sessionID] = nil
        itemsBySession[sessionID] = nil
        sessionsWithOlderItems.remove(sessionID)
        liveStates[sessionID] = nil
        pending[sessionID] = nil
        bufferedText[sessionID] = nil
        bufferedActivity[sessionID] = nil
    }

    private func apply(_ live: Hubloo_V1_LiveEvent) {
        switch live.change {
        case .textDelta(let delta):
            bufferedText[live.sessionID, default: [:]][delta.itemID, default: ""] += delta.text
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
            try? await sleep(interval)
            self?.flushLive()
        }
    }

    /// Shows the live text and activities buffered since the last flush, in one change.
    func flushLive() {
        flushTask = nil
        guard !bufferedText.isEmpty || !bufferedActivity.isEmpty else { return }
        var states = liveStates
        for (sessionID, texts) in bufferedText where sessionsByID[sessionID] != nil {
            for (itemID, text) in texts {
                states[sessionID, default: LiveState()].text[itemID, default: ""] += text
            }
        }
        for (sessionID, activity) in bufferedActivity where sessionsByID[sessionID] != nil {
            states[sessionID, default: LiveState()].activity = activity
        }
        bufferedText = [:]
        bufferedActivity = [:]
        liveStates = states
    }
}
