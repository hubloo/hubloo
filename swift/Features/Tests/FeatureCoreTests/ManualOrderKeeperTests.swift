import FeatureTesting
import Foundation
import Kit
import Synchronization
import Testing

@testable import FeatureCore

private let now = Date(timeIntervalSince1970: 1_000_000)

@MainActor @Suite struct ManualOrderKeeperTests {
    @Test func findsTheArchivedSessionsOfTheOrder() {
        let sessions = [
            PreviewFixtures.session("a", "A", cwd: "/a", state: .done, archived: true, now: now),
            PreviewFixtures.session("b", "B", cwd: "/b", state: .done, now: now),
            PreviewFixtures.session("c", "C", cwd: "/c", state: .done, archived: true, now: now),
        ]
        let byID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        #expect(ManualOrderKeeper.archivedInOrder(["a", "b", "offline"]) { byID[$0] } == ["a"])
        #expect(ManualOrderKeeper.archivedInOrder([]) { byID[$0] }.isEmpty)
    }

    @Test func dropsTheSessionsTheStoreHoldsArchived() async throws {
        let archived = PreviewFixtures.session("a", "A", cwd: "/a", state: .done, archived: true, now: now)
        let kept = PreviewFixtures.session("b", "B", cwd: "/b", state: .done, now: now)
        let store = Store(snapshot: StoreSnapshot(machines: ["m": .init(sessions: [archived, kept])]))
        await connect(store, listing: [kept], archived: [archived])
        let settings = PreviewFixtures.settingsModel()
        try settings.update { $0.order.sessions = ["a", "b", "offline"] }

        let keeper = Task { await ManualOrderKeeper.run(store: store, settings: settings) }
        await eventually("the archived session to leave the order") { !settings.settings.order.sessions.contains("a") }
        keeper.cancel()
        await store.disconnect(machine: "m")

        #expect(settings.settings.order.sessions == ["b", "offline"])
    }

    @Test func dropsASessionArchivedOnceItRuns() async throws {
        let kept = PreviewFixtures.session("b", "B", cwd: "/b", state: .done, now: now)
        let store = Store(snapshot: StoreSnapshot(machines: ["m": .init(sessions: [kept])]))
        let transport = FakeTransport()
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = [kept] })
        let stream = ScriptedStreamTransport()
        await store.connect(machine: "m", client: ServiceClient(transport: transport), transport: stream)
        let settings = PreviewFixtures.settingsModel()
        try settings.update { $0.order.sessions = ["b", "c"] }

        let keeper = Task { await ManualOrderKeeper.run(store: store, settings: settings) }
        var archived = kept
        archived.archived = true
        stream.connection.pushSession(archived, seq: 1)
        await eventually("the session archived to leave the order") { !settings.settings.order.sessions.contains("b") }
        keeper.cancel()
        await store.disconnect(machine: "m")

        #expect(settings.settings.order.sessions == ["c"])
    }

    @Test func dropsASessionTheCacheRestoresArchived() async throws {
        let archived = PreviewFixtures.session("a", "A", cwd: "/a", state: .done, archived: true, now: now)
        let cache = FixedCache(snapshot: StoreSnapshot(machines: ["m": .init(sessions: [archived])]))
        let store = Store(cache: cache)
        let settings = PreviewFixtures.settingsModel()
        try settings.update { $0.order.sessions = ["a", "b"] }

        let keeper = Task { await ManualOrderKeeper.run(store: store, settings: settings) }
        await Task.yield()
        await store.restoreCache()
        await connect(store, archived: [archived])
        await eventually("the archived session to leave the order") { !settings.settings.order.sessions.contains("a") }
        keeper.cancel()
        await store.disconnect(machine: "m")

        #expect(settings.settings.order.sessions == ["b"])
    }

    @Test func dropsAnArchivedSessionTheOrderGains() async throws {
        let archived = PreviewFixtures.session("a", "A", cwd: "/a", state: .done, archived: true, now: now)
        let store = Store()
        await connect(store, archived: [archived])
        let settings = PreviewFixtures.settingsModel()

        let keeper = Task { await ManualOrderKeeper.run(store: store, settings: settings) }
        await Task.yield()
        try settings.update { $0.order.sessions = ["b", "a"] }
        await eventually("the archived session to leave the order") { !settings.settings.order.sessions.contains("a") }
        keeper.cancel()
        await store.disconnect(machine: "m")

        #expect(settings.settings.order.sessions == ["b"])
    }

    @Test func asksAgainForASessionTheServiceFailedToRead() async throws {
        let archived = PreviewFixtures.session("a", "A", cwd: "/a", state: .done, archived: true, now: now)
        let store = Store()
        let transport = await connect(store)
        let failures = Mutex(1)
        transport.on("GET", "/v1/sessions/a") { _ in
            if failures.withLock({ count in
                defer { count -= 1 }; return count > 0
            }) {
                throw URLError(.networkConnectionLost)
            }
            return Hubloo_V1_GetSessionResponse.with { $0.session = archived }
        }
        let settings = PreviewFixtures.settingsModel()
        try settings.update { $0.order.sessions = ["a", "b"] }

        let keeper = Task {
            await ManualOrderKeeper.run(store: store, settings: settings, retryDelays: [.milliseconds(1)])
        }
        await eventually("the archived session to leave the order") { !settings.settings.order.sessions.contains("a") }
        keeper.cancel()
        await store.disconnect(machine: "m")

        #expect(settings.settings.order.sessions == ["b"])
        #expect(transport.requests.filter { $0.path == "/v1/sessions/a" }.count == 2)
    }

    @Test func asksForTheUnknownSessionsOfTheOrderOnceEach() async throws {
        let store = Store()
        let transport = await connect(store)
        // As the service answers a session it does not have: no retry, however soon it would come.
        transport.on("GET", "/v1/sessions/gone", failWith: "SESSION_NOT_FOUND")
        transport.on("GET", "/v1/sessions/b", failWith: "SESSION_NOT_FOUND")
        let settings = PreviewFixtures.settingsModel()
        try settings.update { $0.order.sessions = ["gone"] }

        let keeper = Task {
            await ManualOrderKeeper.run(store: store, settings: settings, retryDelays: [.milliseconds(1)])
        }
        await eventually("the session gone asked for") {
            transport.requests.contains { $0.path == "/v1/sessions/gone" }
        }
        try settings.update { $0.order.sessions = ["gone", "b"] }
        await eventually("the session b asked for") { transport.requests.contains { $0.path == "/v1/sessions/b" } }
        await letRun(turns: 50)
        keeper.cancel()
        await store.disconnect(machine: "m")

        #expect(transport.requests.filter { $0.path == "/v1/sessions/gone" }.count == 1)
        #expect(settings.settings.order.sessions == ["gone", "b"], "a session no machine has stays")
    }

    @Test func waitsUntilItMayAskWithAMachineLive() async throws {
        let store = Store()
        let transport = await connect(store)
        await eventually("the machine to be live") { store.connectionState(of: "m") == .live }
        let archived = PreviewFixtures.session("far", "Far", cwd: "/far", state: .done, archived: true, now: now)
        transport.on("GET", "/v1/sessions/far", answer: Hubloo_V1_GetSessionResponse.with { $0.session = archived })
        let settings = PreviewFixtures.settingsModel()
        try settings.update { $0.order.sessions = ["far"] }
        let gate = AskGate()

        let keeper = Task { await ManualOrderKeeper.run(store: store, settings: settings, canAsk: { gate.isOpen }) }
        await letRun(turns: 50)
        #expect(!transport.requests.contains { $0.path == "/v1/sessions/far" })

        gate.isOpen = true
        await eventually("the archived session to leave the order") { settings.settings.order.sessions.isEmpty }
        keeper.cancel()
        await store.disconnect(machine: "m")
    }

    /// connect follows the machine m through a stream that goes live, its service listing listing
    /// and answering for each of archived by id; returns the transport of its requests.
    @discardableResult
    private func connect(
        _ store: Store, listing: [Hubloo_V1_Session] = [], archived: [Hubloo_V1_Session] = []
    ) async -> FakeTransport {
        let transport = FakeTransport()
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = listing })
        for session in archived {
            transport.on(
                "GET", "/v1/sessions/\(session.id)", answer: Hubloo_V1_GetSessionResponse.with { $0.session = session })
        }
        await store.connect(
            machine: "m", client: ServiceClient(transport: transport), transport: ScriptedStreamTransport())
        return transport
    }

    /// letRun lets the main actor run for turns of a millisecond, for a check that something does not
    /// happen.
    private func letRun(turns: Int) async {
        for _ in 0..<turns {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(1))
        }
    }
}

/// FixedCache holds one snapshot and writes nothing.
private struct FixedCache: Cache {
    let snapshot: StoreSnapshot

    func load() async -> StoreSnapshot { snapshot }
    func write(_ batch: CacheBatch) async throws {}
    func wipe() async throws {}
}
