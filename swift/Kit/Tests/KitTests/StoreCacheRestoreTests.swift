import Foundation
import Testing

@testable import Kit

private func session(_ id: String) -> Hubloo_V1_Session {
    .with {
        $0.id = id
        $0.state = .waiting
    }
}

/// The app makes its store at once and reads its cache into it before it connects.
@MainActor @Suite struct StoreCacheRestoreTests {
    private let http = FakeHTTPTransport()
    private let sleeper = ManualSleeper()
    private let cache = MemoryCache()

    /// Fills the cache with machine m1 of service mch_1, holding sessions at cursor 33.
    private func fillCache(_ sessions: [String]) async {
        await cache.write(
            CacheBatch(machines: [
                "m1": .init(replaces: true, identity: "mch_1", cursor: 33, sessions: sessions.map(session))
            ]))
    }

    @Test func restoresTheCacheBeforeTheFirstPageOfTheService() async throws {
        await fillCache(["ses_1", "ses_2"])
        let store = Store(cache: DeferredCache { [cache] in cache }, sleep: sleeper.sleep)
        #expect(store.sessions().isEmpty)

        await store.restoreCache()
        #expect(store.sessions().map(\.id).sorted() == ["ses_1", "ses_2"])

        let stream = FakeStreamTransport()
        let socket = stream.queue(cursor: 40, identity: "mch_1")
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: stream)

        await eventually("live") { store.connectionState(of: "m1") == .live }
        #expect(socket.subscriptions == [33])
        #expect(http.requests.isEmpty)
        await store.disconnect(machine: "m1")
    }

    @Test func restoresNothingOverAMachineTheStoreAlreadyHolds() async throws {
        await fillCache(["ses_old"])
        let store = Store(cache: cache, sleep: sleeper.sleep)
        store.apply(.reload(sessions: [session("ses_1")], cursor: 50), from: "m1")

        await store.restoreCache()

        #expect(store.sessions().map(\.id) == ["ses_1"])
    }

    @Test func aCacheThatCannotOpenHoldsNothingAndDropsTheWrites() async throws {
        struct Refused: Error {}
        let deferred = DeferredCache { throw Refused() }
        let store = Store(cache: deferred, sleep: sleeper.sleep)

        await store.restoreCache()
        store.apply(.reload(sessions: [session("ses_1")], cursor: 50), from: "m1")
        await store.flushCache()

        #expect(await deferred.isOpen == false)
        #expect(await deferred.load().machines.isEmpty)
        #expect(store.sessions().map(\.id) == ["ses_1"])
    }

    @Test func aDeferredCacheWritesThroughOnceOpen() async throws {
        let deferred = DeferredCache { [cache] in cache }
        let store = Store(cache: deferred, sleep: sleeper.sleep)

        store.apply(.reload(sessions: [session("ses_1")], cursor: 50), from: "m1")
        await store.flushCache()

        #expect(await deferred.isOpen)
        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.cursor == 50)
        #expect(machine.sessions.map(\.id) == ["ses_1"])
    }

    @Test func writesTheCacheOnItsOwnOnTheClockOfTheApp() async throws {
        let store = Store(cache: DeferredCache { [cache] in cache }, cacheInterval: .milliseconds(10))

        store.apply(.reload(sessions: [session("ses_1")], cursor: 50), from: "m1")

        await eventually("the write") { await cache.load().machines["m1"]?.cursor == 50 }
    }

    @Test func forgetsTheMachinesTheAppNoLongerFollowsInTheCacheToo() async throws {
        await cache.write(
            CacheBatch(machines: [
                "m_old": .init(replaces: true, identity: "mch_old", cursor: 33, sessions: [session("ses_old")])
            ]))
        let store = Store(cache: cache, sleep: sleeper.sleep)
        await store.restoreCache()
        #expect(store.sessions().map(\.id) == ["ses_old"])

        await store.forgetMachines(except: ["m_new"])
        let stream = FakeStreamTransport()
        let socket = stream.queue(cursor: 40, identity: "mch_new")
        http.on(
            "GET", "/v1/sessions",
            answer: Hubloo_V1_ListSessionsResponse.with {
                $0.sessions = [session("ses_new")]
                $0.cursor = 40
            })
        await store.connect(machine: "m_new", client: ServiceClient(transport: http), transport: stream)
        await eventually("live") { store.connectionState(of: "m_new") == .live }
        await store.flushCache()

        #expect(store.sessions().map(\.id) == ["ses_new"])
        #expect(store.machine(of: "ses_old") == nil)
        let held = await cache.load()
        #expect(held.machines["m_old"] == nil)
        #expect(held.machines["m_new"]?.sessions.map(\.id) == ["ses_new"])
        #expect(socket.subscriptions == [40])
        await store.disconnect(machine: "m_new")
    }
}
