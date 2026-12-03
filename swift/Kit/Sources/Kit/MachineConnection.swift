import Foundation
import OSLog
import SwiftProtobuf

/// A MachineConnection keeps the app in sync with the stream of one machine. It opens the stream,
/// reads Hello, subscribes after the last event it applied, then hands every frame over in order.
/// It never changes state on its own: the owner applies what it hands over.
///
/// A broken, silent or out-of-order stream is dropped and opened again; the service replays what
/// was missed. Now and then a Ping asks for the fingerprint of the state of the service: once every
/// event up to its cursor is applied, a digest of the sessions held that differs from it shows a
/// change missed with no gap in the sequences, and the sessions are reloaded. The connection runs
/// from start() to stop().
public actor MachineConnection {
    /// Sleep waits for a duration; tests replace it to drive time by hand.
    public typealias Sleep = @Sendable (Duration) async throws -> Void
    /// Now reads the time the next try is due from; tests replace it with a fixed date.
    public typealias Now = @Sendable () -> Date
    /// Fingerprint returns the digest of the sessions not archived the owner holds, as
    /// StateFingerprint describes it (SessionsDigest), or nil to compare nothing.
    public typealias Fingerprint = @Sendable () async -> Data?

    private enum Drop: Error {
        case gap, resync, silent, handshakeTimeout
    }

    private struct Opened: Sendable {
        let connection: any StreamConnection
        let hello: Hubloo_V1_Hello
    }

    private let client: ServiceClient
    private let transport: any StreamTransport
    private let policy: SyncPolicy
    private let sleep: Sleep
    private let now: Now
    private let random: @Sendable () -> Double
    private let onUpdate: @Sendable (SyncUpdate) async -> Void
    private let fingerprint: Fingerprint?

    /// The current state.
    public private(set) var state: ConnectionState = .offline
    /// The sequence of the last event handed over.
    public private(set) var lastSeq: Int64
    /// The identity the service gave itself in its last Hello: the cursor only means something to it.
    public private(set) var identity: String

    private var needsReload: Bool
    private var running = false
    /// Counts the runs; a run hands nothing over once a newer one, or stop(), replaced it.
    private var generation = 0
    /// The failures that set the delay before the next try; reconnectNow() starts it over.
    private var failures = 0
    /// The failures in a row the state tells, which reconnectNow() leaves: the line of a lost
    /// connection keeps counting across a retry the user asked for.
    private var failuresInARow = 0
    private var runTask: Task<Void, Never>?
    private var backoffTask: Task<Void, Error>?
    private var heartbeatTask: Task<Void, Never>?
    private var connection: (any StreamConnection)?
    private var connectionNumber = 0
    private var drop: Drop?
    private var missedPongs = 0
    private var nonce: Int64 = 0
    /// The Pings since the last one that asked for the fingerprint, across streams.
    private var pingsSinceFingerprint: Int?
    /// The fingerprints in a row that differed from the sessions held.
    private var mismatches = 0
    /// Set while a reload a fingerprint asked for is pending; then the cursor of that reload, at
    /// which nothing is compared again: only once the cursor moved.
    private var reloadingForFingerprint = false
    private var reloadedForFingerprint: Int64?

    /// Creates the connection of a machine reached through client and transport, resuming after
    /// lastSeq, the cursor of a cache given by the service of identity; without one (0) it reloads the
    /// sessions first and resumes after their cursor. fingerprint, when given, is checked against
    /// the service's every policy.fingerprintEvery pings. onUpdate receives every update, one at a
    /// time, never after stop() returned.
    public init(
        client: ServiceClient, transport: any StreamTransport, lastSeq: Int64 = 0, identity: String = "",
        policy: SyncPolicy = SyncPolicy(),
        sleep: @escaping Sleep = SystemClock.sleep,
        now: @escaping Now = SystemClock.now,
        random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
        fingerprint: Fingerprint? = nil,
        onUpdate: @escaping @Sendable (SyncUpdate) async -> Void
    ) {
        self.client = client
        self.transport = transport
        self.lastSeq = lastSeq
        self.identity = identity
        self.needsReload = lastSeq == 0
        self.policy = policy
        self.sleep = sleep
        self.now = now
        self.random = random
        self.onUpdate = onUpdate
        self.fingerprint = fingerprint
    }

    /// Starts keeping in sync, until stop().
    public func start() {
        guard runTask == nil else { return }
        running = true
        failures = 0
        failuresInARow = 0
        generation += 1
        let generation = generation
        runTask = Task { await self.run(generation) }
    }

    /// Stops keeping in sync, closes the stream, and returns once nothing more will be handed over.
    public func stop() async {
        running = false
        generation += 1
        let run = runTask
        runTask = nil
        run?.cancel()
        backoffTask?.cancel()
        closeConnection()
        await run?.value
        guard !running else { return }
        state = .offline
        await onUpdate(.state(.offline))
    }

    /// Reconnects right away: the app calls it when the network comes back, on wake and in the
    /// foreground, and for the machine whose lost connection the user asks to retry. A pending retry
    /// happens now, the delays starting over while the state keeps counting the failures in a row; a
    /// live stream is probed, and dropped if it stays silent.
    public func reconnectNow() async {
        guard running else { return }
        if let backoffTask {
            failures = 0
            backoffTask.cancel()
        } else if let connection, state == .live {
            missedPongs = policy.missedPongs
            startHeartbeat(on: connection, after: policy.probeTimeout)
            await ping(connection)
        }
    }

    /// Connects again and again until stop(). The failures go back to 0 only once a stream answered
    /// a ping, so a stream that keeps breaking right away backs off even when events flow.
    private func run(_ generation: Int) async {
        while isCurrent(generation) {
            await publish(
                failuresInARow == 0 ? .connecting : .reconnecting(attempt: failuresInARow, next: nil), generation)
            let reason = await connectOnce(generation)
            guard isCurrent(generation) else { return }
            let immediate = failures == 0 && (reason == .gap || reason == .resync)
            failures += 1
            failuresInARow += 1
            if !immediate {
                let delay = policy.backoff(attempt: failures, random: random())
                let next = now().addingTimeInterval(delay / .seconds(1))
                await publish(.reconnecting(attempt: failuresInARow, next: next), generation)
                await waitBeforeRetry(delay)
            }
        }
    }

    private func isCurrent(_ generation: Int) -> Bool {
        running && generation == self.generation
    }

    /// Hands update over, unless the run is no longer the current one.
    private func deliver(_ update: SyncUpdate, _ generation: Int) async throws {
        guard isCurrent(generation) else { throw CancellationError() }
        await onUpdate(update)
    }

    /// Opens the stream and follows it until it ends; returns why it was dropped, nil when it broke.
    private func connectOnce(_ generation: Int) async -> Drop? {
        drop = nil
        do {
            let opened = try await openTelling(generation)
            guard isCurrent(generation) else {
                opened.connection.close()
                return nil
            }
            connectionNumber += 1
            connection = opened.connection
            defer { closeConnection() }
            try await deliver(.hello(opened.hello), generation)
            // A service behind the cache lost the events the cache has seen, and another service
            // never saw them: only a reload is true.
            if lastSeq > opened.hello.cursor || isAnotherService(opened.hello) { needsReload = true }
            if opened.hello.hasMachine { identity = opened.hello.machine.id }
            // The stream resumes after the cursor of the reload, never after Hello's: the events
            // between the two are replayed rather than skipped.
            if needsReload { try await reload(generation) }
            try await send(.subscribe(.with { $0.after = lastSeq }), on: opened.connection)
            missedPongs = 0
            await publish(.live, generation)
            startHeartbeat(on: opened.connection, after: policy.heartbeat)
            while true {
                try await handle(opened.connection.receive(), generation)
            }
        } catch let reason as Drop {
            return reason
        } catch {
            return drop
        }
    }

    /// Reloads the sessions; the stream then resumes after their cursor.
    private func reload(_ generation: Int) async throws {
        let response = try await client.listAllSessions(includeArchived: false)
        try await deliver(.reload(sessions: response.sessions, cursor: response.cursor), generation)
        lastSeq = response.cursor
        needsReload = false
        reloadedForFingerprint = reloadingForFingerprint ? response.cursor : nil
        reloadingForFingerprint = false
    }

    private func handle(_ data: Data, _ generation: Int) async throws {
        let frame = try Hubloo_V1_ServerFrame(serializedBytes: data)
        missedPongs = 0
        switch frame.frame {
        case .event(let event):
            guard event.seq > lastSeq else { return }
            guard event.seq == lastSeq + 1 else { throw Drop.gap }
            try await deliver(.event(event), generation)
            lastSeq = event.seq
        case .live(let live):
            try await deliver(.live(live), generation)
        case .resync:
            needsReload = true
            throw Drop.resync
        case .pong(let pong):
            failures = 0
            failuresInARow = 0
            if await missedAChange(pong) {
                needsReload = true
                reloadingForFingerprint = true
                throw Drop.resync
            }
        case .hello, nil:
            break
        }
    }

    private func startHeartbeat(on connection: any StreamConnection, after first: Duration) {
        heartbeatTask?.cancel()
        let number = connectionNumber
        heartbeatTask = Task { await self.heartbeat(on: connection, number: number, after: first) }
    }

    /// Pings the service on a quiet connection, and drops the connection once too many pings went
    /// unanswered. Any frame counts as an answer.
    private func heartbeat(on connection: any StreamConnection, number: Int, after first: Duration) async {
        var delay = first
        while true {
            do { try await sleep(delay) } catch { return }
            guard number == connectionNumber, self.connection != nil else { return }
            if missedPongs >= policy.missedPongs {
                drop = .silent
                connection.close()
                return
            }
            missedPongs += 1
            await ping(connection)
            delay = policy.heartbeat
        }
    }

    private func waitBeforeRetry(_ delay: Duration) async {
        let sleep = sleep
        let task = Task { try await sleep(delay) }
        backoffTask = task
        // The wait is its own task so that reconnectNow() can end it; stop() cancels the run, which
        // must end it too, even when it comes before the wait started.
        await withTaskCancellationHandler {
            _ = try? await task.value
        } onCancel: {
            task.cancel()
        }
        backoffTask = nil
    }

    private func closeConnection() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        connection?.close()
        connection = nil
    }

    private func publish(_ state: ConnectionState, _ generation: Int) async {
        guard isCurrent(generation), state != self.state else { return }
        self.state = state
        await onUpdate(.state(state))
    }
}

/// The opening of the stream of a MachineConnection.
extension MachineConnection {
    /// Connects and reads Hello within the handshake timeout.
    private func open() async throws -> Opened {
        let transport = transport
        let sleep = sleep
        let timeout = policy.handshakeTimeout
        return try await withThrowingTaskGroup(of: Opened?.self) { group in
            group.addTask {
                let connection = try await transport.connect()
                do {
                    return Opened(connection: connection, hello: try await Self.readHello(connection))
                } catch {
                    connection.close()
                    throw error
                }
            }
            group.addTask {
                try await sleep(timeout)
                return nil
            }
            defer { group.cancelAll() }
            if let opened = try await group.next() ?? nil { return opened }
            group.cancelAll()
            while let late = try? await group.next() { late?.connection.close() }
            throw Drop.handshakeTimeout
        }
    }

    /// openTelling opens the stream, and hands over why it failed when it does.
    private func openTelling(_ generation: Int) async throws -> Opened {
        do {
            return try await open()
        } catch {
            try await deliver(.failure(ConnectionFailure(error)), generation)
            throw error
        }
    }

    private static func readHello(_ connection: any StreamConnection) async throws -> Hubloo_V1_Hello {
        let data = try await withTaskCancellationHandler {
            try await connection.receive()
        } onCancel: {
            connection.close()
        }
        guard case .hello(let hello) = try Hubloo_V1_ServerFrame(serializedBytes: data).frame else {
            throw WebSocketError.protocolViolation
        }
        return hello
    }

    private func isAnotherService(_ hello: Hubloo_V1_Hello) -> Bool {
        hello.hasMachine && !identity.isEmpty && hello.machine.id != identity
    }
}

/// The pings of a MachineConnection, and the fingerprint their pongs bring.
extension MachineConnection {
    private func ping(_ connection: any StreamConnection) async {
        nonce += 1
        let every = max(policy.fingerprintEvery, 1) << min(mismatches, 4)
        let asks = fingerprint != nil && (pingsSinceFingerprint.map { $0 + 1 >= every } ?? true)
        pingsSinceFingerprint = asks ? 0 : (pingsSinceFingerprint ?? 0) + 1
        try? await send(
            .ping(
                .with {
                    $0.nonce = nonce
                    $0.fingerprint = asks
                }), on: connection)
    }

    private func send(_ frame: Hubloo_V1_ClientFrame.OneOf_Frame, on connection: any StreamConnection) async throws {
        var message = Hubloo_V1_ClientFrame()
        message.frame = frame
        try await connection.send(message.serializedData())
    }

    /// Tells whether the fingerprint of pong shows a change missed: the owner, having applied every
    /// event up to its cursor, holds other sessions not archived. At another cursor, the events in
    /// between explain the difference. A service that does not digest the sessions not archived
    /// apart leaves nothing to compare: the owner holds the archived sessions only on demand.
    private func missedAChange(_ pong: Hubloo_V1_Pong) async -> Bool {
        guard pong.hasFingerprint, pong.fingerprint.cursor == lastSeq, let fingerprint else { return false }
        guard !pong.fingerprint.activeSessions.isEmpty, reloadedForFingerprint != lastSeq else { return false }
        guard let held = await fingerprint() else { return false }
        guard held != pong.fingerprint.activeSessions else {
            mismatches = 0
            return false
        }
        mismatches += 1
        Self.logger.warning(
            "the sessions held differ from the fingerprint at \(self.lastSeq), \(self.mismatches) time(s) in a row")
        return true
    }

    private static let logger = Logger(subsystem: "com.hubloo.kit", category: "sync")
}
