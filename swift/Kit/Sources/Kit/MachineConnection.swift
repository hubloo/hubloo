import Foundation
import SwiftProtobuf

/// ConnectionState is how the app stands with the stream of a machine, for the UI.
public enum ConnectionState: Sendable, Equatable {
    /// Opening the stream, nothing failed yet.
    case connecting
    /// Subscribed: the events arrive as they happen.
    case live
    /// The stream broke or could not open; attempt counts the failures in a row.
    case reconnecting(attempt: Int)
    /// Not trying: stopped, or never started.
    case offline
}

/// SyncUpdate is what a MachineConnection hands its owner, in the order it must be applied.
public enum SyncUpdate: Sendable {
    /// The connection state changed.
    case state(ConnectionState)
    /// The service opened the stream.
    case hello(Hubloo_V1_Hello)
    /// The sessions were reloaded: they replace those known, and the stream resumes after cursor.
    case reload(sessions: [Hubloo_V1_Session], cursor: Int64)
    /// A durable event, in sequence.
    case event(Hubloo_V1_Event)
    /// A passing event.
    case live(Hubloo_V1_LiveEvent)
}

/// SyncPolicy holds the delays of a MachineConnection.
public struct SyncPolicy: Sendable {
    /// How often a Ping goes out on a quiet connection.
    public var heartbeat: Duration = .seconds(15)
    /// How many Pings may go unanswered before the connection counts as dead.
    public var missedPongs = 2
    /// How long the service may take to open the stream and say Hello.
    public var handshakeTimeout: Duration = .seconds(10)
    /// How long a live connection may stay silent after a probe, once the app asked to reconnect.
    public var probeTimeout: Duration = .seconds(5)
    /// The delay before the first retry; it doubles with each failure.
    public var backoffBase: Duration = .milliseconds(500)
    /// The longest delay between two retries.
    public var backoffCap: Duration = .seconds(30)

    public init() {}

    /// The delay before retry attempt: exponential, capped, and jittered over its upper half so the
    /// clients of a restarted service do not come back all at once. random is in 0..<1.
    public func backoff(attempt: Int, random: Double) -> Duration {
        let exponential = backoffBase * Double(1 << min(max(attempt - 1, 0), 20))
        return min(exponential, backoffCap) * (0.5 + random / 2)
    }
}

/// A MachineConnection keeps the app in sync with the stream of one machine. It opens the stream,
/// reads Hello, subscribes after the last event it applied, then hands every frame over in order.
/// It never changes state on its own: the owner applies what it hands over.
///
/// A broken, silent or out-of-order stream is dropped and opened again; the service replays what
/// was missed. The connection runs from start() to stop().
public actor MachineConnection {
    /// Sleep waits for a duration; tests replace it to drive time by hand.
    public typealias Sleep = @Sendable (Duration) async throws -> Void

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
    private let random: @Sendable () -> Double
    private let onUpdate: @Sendable (SyncUpdate) async -> Void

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
    private var failures = 0
    private var runTask: Task<Void, Never>?
    private var backoffTask: Task<Void, Error>?
    private var heartbeatTask: Task<Void, Never>?
    private var connection: (any StreamConnection)?
    private var connectionNumber = 0
    private var drop: Drop?
    private var missedPongs = 0
    private var nonce: Int64 = 0

    /// Creates the connection of a machine reached through client and transport, resuming after
    /// lastSeq, the cursor of a cache given by the service of identity; without one (0) it reloads the
    /// sessions first and resumes after their cursor. onUpdate receives every update, one at a time,
    /// never after stop() returned.
    public init(
        client: ServiceClient, transport: any StreamTransport, lastSeq: Int64 = 0, identity: String = "",
        policy: SyncPolicy = SyncPolicy(),
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
        random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
        onUpdate: @escaping @Sendable (SyncUpdate) async -> Void
    ) {
        self.client = client
        self.transport = transport
        self.lastSeq = lastSeq
        self.identity = identity
        self.needsReload = lastSeq == 0
        self.policy = policy
        self.sleep = sleep
        self.random = random
        self.onUpdate = onUpdate
    }

    /// Starts keeping in sync, until stop().
    public func start() {
        guard runTask == nil else { return }
        running = true
        failures = 0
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
    /// foreground. A pending retry happens now; a live stream is probed, and dropped if it stays
    /// silent.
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

    /// Connects again and again until stop(). failures goes back to 0 only once a stream answered a
    /// ping, so a stream that keeps breaking right away backs off even when events flow.
    private func run(_ generation: Int) async {
        while isCurrent(generation) {
            await publish(failures == 0 ? .connecting : .reconnecting(attempt: failures), generation)
            let reason = await connectOnce(generation)
            guard isCurrent(generation) else { return }
            let immediate = failures == 0 && (reason == .gap || reason == .resync)
            failures += 1
            if !immediate {
                await publish(.reconnecting(attempt: failures), generation)
                await waitBeforeRetry(policy.backoff(attempt: failures, random: random()))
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
            let opened = try await open()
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

    /// Reloads the sessions; the stream then resumes after their cursor.
    private func reload(_ generation: Int) async throws {
        let response = try await client.listAllSessions(includeArchived: true)
        try await deliver(.reload(sessions: response.sessions, cursor: response.cursor), generation)
        lastSeq = response.cursor
        needsReload = false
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
        case .pong:
            failures = 0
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

    private func ping(_ connection: any StreamConnection) async {
        nonce += 1
        try? await send(.ping(.with { $0.nonce = nonce }), on: connection)
    }

    private func send(_ frame: Hubloo_V1_ClientFrame.OneOf_Frame, on connection: any StreamConnection) async throws {
        var message = Hubloo_V1_ClientFrame()
        message.frame = frame
        try await connection.send(message.serializedData())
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
