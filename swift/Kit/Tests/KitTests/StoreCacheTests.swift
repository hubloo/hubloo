import Foundation
import SwiftProtobuf
import Synchronization
import Testing

@testable import Kit

private func session(_ id: String) -> Hubloo_V1_Session {
    .with {
        $0.id = id
        $0.state = .waiting
    }
}

private func item(_ position: Int64) -> Hubloo_V1_Item {
    .with {
        $0.id = "itm_\(position)"
        $0.sessionID = "ses_1"
        $0.position = position
    }
}

private func gitEvent(_ seq: Int64, _ sessionID: String, branch: String) -> SyncUpdate {
    .event(
        .with {
            $0.seq = seq
            $0.git = .with {
                $0.sessionID = sessionID
                $0.branch = branch
            }
        })
}

private func projectEvent(_ seq: Int64, _ id: String, name: String) -> SyncUpdate {
    .event(
        .with {
            $0.seq = seq
            $0.project = .with {
                $0.id = id
                $0.name = name
            }
        })
}

private func hello(_ identity: String) -> SyncUpdate {
    .hello(.with { $0.machine = .with { $0.id = identity } })
}

/// A transport holding every request until the test answers it.
private final class GatedTransport: Transport {
    private let pending = Mutex<[CheckedContinuation<HTTPResponse, Error>]>([])

    var waiting: Int { pending.withLock { $0.count } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try await withCheckedThrowingContinuation { continuation in
            pending.withLock { $0.append(continuation) }
        }
    }

    /// Answers the oldest request with message.
    func answer(_ message: some SwiftProtobuf.Message) {
        let continuation = pending.withLock { $0.removeFirst() }
        let body = (try? message.serializedData()) ?? Data()
        continuation.resume(returning: HTTPResponse(status: 200, headers: [:], body: body))
    }
}

/// A cache whose writes all fail.
private actor FailingCache: Cache {
    private(set) var wipes = 0

    func load() -> StoreSnapshot { StoreSnapshot() }

    func write(_ batch: CacheBatch) throws {
        throw CancellationError()
    }

    func wipe() {
        wipes += 1
    }
}

@MainActor @Suite struct StoreCacheTests {
    private let http = FakeHTTPTransport()
    private let sleeper = ManualSleeper()
    private let cache = MemoryCache()

    /// Fills the cache with machine m1 of service mch_1, holding sessions at cursor.
    private func fillCache(_ sessions: [String] = ["ses_1"], cursor: Int64 = 33) async {
        await cache.write(
            CacheBatch(machines: [
                "m1": .init(replaces: true, identity: "mch_1", cursor: cursor, sessions: sessions.map(session))
            ]))
    }

    private func makeStore() async -> Store {
        Store(snapshot: await cache.load(), cache: cache, sleep: sleeper.sleep)
    }

    @Test func opensOnTheCacheThenResumesAfterItsCursor() async throws {
        await fillCache()
        let store = await Store.load(from: cache)
        #expect(store.sessions().map(\.id) == ["ses_1"])

        let stream = FakeStreamTransport()
        let socket = stream.queue(cursor: 40, identity: "mch_1")
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: stream)

        await eventually("live") { store.connectionState(of: "m1") == .live }
        #expect(socket.subscriptions == [33])
        #expect(http.requests.isEmpty)
        await store.disconnect(machine: "m1")
    }

    @Test func writesTheChangesTogetherOnceTheIntervalPassed() async throws {
        let store = await makeStore()

        store.apply(.reload(sessions: [session("ses_1")], cursor: 10), from: "m1")
        store.apply(sessionEvent(11, session("ses_2")), from: "m1")
        store.apply(sessionEvent(12, session("ses_3")), from: "m1")
        #expect(await cache.batches.isEmpty)
        await sleeper.fire(.seconds(1))

        await eventually("the write") { await !cache.batches.isEmpty }
        #expect(await cache.batches.count == 1)
        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.cursor == 12)
        #expect(Set(machine.sessions.map(\.id)) == ["ses_1", "ses_2", "ses_3"])
        #expect(sleeper.pending.isEmpty)
    }

    @Test func aReloadReplacesWhatTheCacheHeld() async throws {
        await fillCache(["ses_old"])
        let store = await makeStore()

        store.apply(.reload(sessions: [session("ses_1")], cursor: 50), from: "m1")
        await store.flushCache()

        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.sessions.map(\.id) == ["ses_1"])
        #expect(machine.cursor == 50)
        #expect(machine.identity == "mch_1")
        #expect(await cache.batches.last?.machines["m1"]?.replaces == true)
    }

    @Test func anotherServiceWipesWhatTheMachineHeld() async throws {
        await fillCache()
        let store = await makeStore()

        store.apply(hello("mch_2"), from: "m1")
        #expect(store.sessions().isEmpty)
        await store.flushCache()

        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.sessions.isEmpty)
        #expect(machine.cursor == 0)
        #expect(machine.identity == "mch_2")
    }

    @Test func writesAndRestoresTheGitStatesAndTheProjects() async throws {
        await fillCache()
        let store = await makeStore()

        store.apply(projectEvent(34, "prj_1", name: "api"), from: "m1")
        store.apply(gitEvent(35, "ses_1", branch: "feat"), from: "m1")
        await store.flushCache()

        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.cursor == 35)
        #expect(machine.gitStates["ses_1"]?.branch == "feat")
        #expect(machine.projects.map(\.id) == ["prj_1"])
        let restored = await makeStore()
        #expect(restored.gitState(for: "ses_1")?.branch == "feat")
        #expect(restored.project("prj_1", of: "m1")?.name == "api")
        #expect(restored.snapshot().machines["m1"]?.projects.map(\.id) == ["prj_1"])

        restored.apply(hello("mch_2"), from: "m1")
        await restored.flushCache()

        #expect(restored.projects(of: "m1").isEmpty)
        #expect(restored.gitState(for: "ses_1") == nil)
        let replaced = try #require(await cache.load().machines["m1"])
        #expect(replaced.projects.isEmpty)
        #expect(replaced.gitStates.isEmpty)
    }

    @Test func aReloadWritesTheGitStatesAndTheProjectsItKeeps() async throws {
        let store = await makeStore()
        store.apply(.reload(sessions: [session("ses_1"), session("ses_2")], cursor: 10), from: "m1")
        store.apply(gitEvent(11, "ses_1", branch: "feat"), from: "m1")
        store.apply(gitEvent(12, "ses_2", branch: "main"), from: "m1")
        store.apply(projectEvent(13, "prj_1", name: "api"), from: "m1")
        await store.flushCache()

        store.apply(.reload(sessions: [session("ses_1")], cursor: 20), from: "m1")
        await store.flushCache()

        let machine = try #require(await cache.load().machines["m1"])
        #expect(await cache.batches.last?.machines["m1"]?.replaces == true)
        #expect(machine.gitStates.mapValues(\.branch) == ["ses_1": "feat"])
        #expect(machine.projects.map(\.id) == ["prj_1"])
    }

    @Test func theSameServiceKeepsWhatTheMachineHeld() async throws {
        await fillCache()
        let store = await makeStore()

        store.apply(hello("mch_1"), from: "m1")
        await store.flushCache()

        #expect(store.sessions().map(\.id) == ["ses_1"])
        #expect(await cache.batches.count == 1)
    }

    @Test func holdsTheLatestPageOfTheItemsOfASession() async throws {
        await fillCache()
        let store = await makeStore()
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        let items = (1...150).map { item(Int64($0)) }
        http.on("GET", "/v1/sessions/ses_1/items", answer: Hubloo_V1_ListItemsResponse.with { $0.items = items })

        try await store.loadItems(for: "ses_1")
        await store.flushCache()

        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.items["ses_1"]?.first?.position == 51)
        #expect(machine.items["ses_1"]?.count == Store.cachedItemsPerSession)
        #expect(machine.sessionsWithOlderItems == ["ses_1"])
        #expect(try #require(machine.openedAt["ses_1"]) > Date(timeIntervalSinceNow: -60))
        let reopened = await makeStore()
        #expect(reopened.items(for: "ses_1")?.count == 100)
        #expect(reopened.hasOlderItems(for: "ses_1"))
        await store.disconnect(machine: "m1")
    }

    @Test func holdsTheModulesOfTheSessions() async throws {
        await fillCache()
        let store = await makeStore()
        let module = Hubloo_V1_ModuleState.with {
            $0.moduleID = "git"
            $0.sessionID = "ses_1"
            $0.version = 2
            $0.view = .with { $0.section = .with { $0.title = "Git" } }
        }

        store.apply(
            .event(
                .with {
                    $0.seq = 34
                    $0.module = module
                }), from: "m1")
        await store.flushCache()

        let reopened = await makeStore()
        #expect(reopened.modules(for: "ses_1") == [module])
        #expect(await cache.load().machines["m1"]?.cursor == 34)
    }

    @Test func disconnectingForgetsTheMachineInTheCache() async throws {
        await fillCache()
        let store = await makeStore()
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())

        await store.disconnect(machine: "m1")
        await store.flushCache()

        #expect(await cache.load().machines.isEmpty)
    }

    @Test func aWipedCacheHoldsAMachineAgainFromItsNextReload() async throws {
        await fillCache()
        let store = await makeStore()

        await store.wipeCache()
        store.apply(sessionEvent(34, session("ses_2")), from: "m1")
        await store.flushCache()
        #expect(await cache.load().machines.isEmpty)
        #expect(store.sessions().count == 2)

        store.apply(.reload(sessions: [session("ses_2")], cursor: 60), from: "m1")
        await store.flushCache()
        #expect(await cache.load().machines["m1"]?.cursor == 60)
    }

    /// Fills the cache with ses_1 at cursor 33, holding the page [itm_1, itm_2].
    private func fillCacheWithAPage() async {
        await cache.write(
            CacheBatch(machines: [
                "m1": .init(
                    replaces: true, identity: "mch_1", cursor: 33, sessions: [session("ses_1")],
                    itemPages: ["ses_1": .init(items: [item(1), item(2)])])
            ]))
    }

    @Test func writesOnlyTheItemsThatChanged() async throws {
        await fillCacheWithAPage()
        let store = await makeStore()

        store.apply(itemEvent(34, item(3)), from: "m1")
        await store.flushCache()

        let page = try #require(await cache.batches.last?.machines["m1"]?.itemPages["ses_1"])
        #expect(!page.replaces)
        #expect(page.items.map(\.id) == ["itm_3"])
        #expect(page.oldestPosition == 1)
        #expect(await cache.load().machines["m1"]?.items["ses_1"]?.map(\.id) == ["itm_1", "itm_2", "itm_3"])
    }

    @Test func dropsAPageLoadingRatherThanHoldItBehindTheCursor() async throws {
        await fillCacheWithAPage()
        let store = await makeStore()
        let gated = GatedTransport()
        await store.connect(machine: "m1", client: ServiceClient(transport: gated), transport: FakeStreamTransport())
        let loading = Task { try await store.loadItems(for: "ses_1") }
        await eventually("the page requested") { gated.waiting == 1 }

        store.apply(itemEvent(34, item(3)), from: "m1")
        await store.flushCache()

        let held = try #require(await cache.load().machines["m1"])
        #expect(held.cursor == 34)
        #expect(held.items["ses_1"] == nil)

        gated.answer(page([item(1), item(2), item(3)]))
        try await loading.value
        await store.flushCache()
        #expect(await cache.load().machines["m1"]?.items["ses_1"]?.map(\.id) == ["itm_1", "itm_2", "itm_3"])
        await store.disconnect(machine: "m1")
    }

    @Test func wipesTheCacheWhenAWriteFails() async {
        let failing = FailingCache()
        let store = Store(cache: failing, sleep: sleeper.sleep)

        store.apply(.reload(sessions: [session("ses_1")], cursor: 10), from: "m1")
        await store.flushCache()

        #expect(await failing.wipes == 1)
    }

    @Test func aStoreWithoutCacheWritesNothing() async {
        let store = Store(sleep: sleeper.sleep)

        store.apply(sessionEvent(1, session("ses_1")), from: "m1")
        await store.flushCache()

        #expect(sleeper.requested.isEmpty)
    }
}
