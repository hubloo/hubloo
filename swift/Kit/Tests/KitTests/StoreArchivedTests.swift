import Foundation
import Testing

@testable import Kit

/// The store loads the sessions not archived with every machine, and reads an archived one only
/// when it is opened.
@MainActor @Suite struct StoreArchivedTests {
    let sleeper = ManualSleeper()

    func connected(_ machines: [String: FakeHTTPTransport], cache: (any Cache)? = nil) async -> Store {
        let store = Store(cache: cache, sleep: sleeper.sleep)
        for (machineID, http) in machines.sorted(by: { $0.key < $1.key }) {
            await store.connect(
                machine: machineID, client: ServiceClient(transport: http), transport: FakeStreamTransport())
        }
        return store
    }

    func answer(_ session: Hubloo_V1_Session) -> Hubloo_V1_GetSessionResponse {
        .with { $0.session = session }
    }

    @Test func readsAnArchivedSessionFromTheMachineThatHasIt() async throws {
        let first = FakeHTTPTransport()
        let second = FakeHTTPTransport()
        second.on("GET", "/v1/sessions/ses_old", answer: answer(session("ses_old", archived: true)))
        let store = await connected(["m1": first, "m2": second])

        let fetched = try await store.fetchSession("ses_old")

        #expect(fetched?.id == "ses_old")
        #expect(store.session("ses_old")?.archived == true)
        #expect(store.machine(of: "ses_old") == "m2")
        #expect(store.sessions().isEmpty, "an archived session is listed nowhere")
        await store.disconnect(machine: "m1")
        await store.disconnect(machine: "m2")
    }

    @Test func readsASessionFoundBySearchFromTheMachineThatFoundIt() async throws {
        let first = FakeHTTPTransport()
        let second = FakeHTTPTransport()
        let hit = Hubloo_V1_SearchResponse.with {
            $0.hits = [.with { $0.session = .with { $0.sessionID = "ses_old" } }]
        }
        first.on("GET", "/v1/search", answer: Hubloo_V1_SearchResponse())
        second.on("GET", "/v1/search", answer: hit)
        second.on("GET", "/v1/sessions/ses_old", answer: answer(session("ses_old", archived: true)))
        let store = await connected(["m1": first, "m2": second])
        _ = try await updates(of: store.search("old"))

        try await store.fetchSession("ses_old")

        #expect(store.machine(of: "ses_old") == "m2")
        #expect(!first.requests.contains { $0.path.hasPrefix("/v1/sessions/ses_old") })
        await store.disconnect(machine: "m1")
        await store.disconnect(machine: "m2")
    }

    @Test func throwsWhenNoMachineHasTheSession() async {
        let store = await connected(["m1": FakeHTTPTransport()])
        await #expect(throws: (any Error).self) { try await store.fetchSession("ses_gone") }
        #expect(store.session("ses_gone") == nil)
        await store.disconnect(machine: "m1")
    }

    @Test func aMachineThatCouldNotAnswerOutweighsOneWithoutTheSession() async {
        let notFound: FakeHTTPTransport.Handler = { _ in
            let envelope = Hubloo_V1_Error.with { $0.code = Store.sessionNotFoundCode }
            return HTTPResponse(status: 404, headers: [:], body: try envelope.serializedData())
        }
        let unavailable: FakeHTTPTransport.Handler = { _ in
            let envelope = Hubloo_V1_Error.with { $0.code = "UNAVAILABLE" }
            return HTTPResponse(status: 503, headers: [:], body: try envelope.serializedData())
        }
        for answers in [(notFound, unavailable), (unavailable, notFound)] {
            let first = FakeHTTPTransport()
            let second = FakeHTTPTransport()
            first.on("GET", "/v1/sessions/ses_old", answers.0)
            second.on("GET", "/v1/sessions/ses_old", answers.1)
            let store = await connected(["m1": first, "m2": second])

            do {
                try await store.fetchSession("ses_old")
                Issue.record("no machine gave the session")
            } catch {
                #expect(!Store.isSessionNotFound(error), "the machine that failed may have it")
            }
            await store.disconnect(machine: "m1")
            await store.disconnect(machine: "m2")
        }
        let alone = FakeHTTPTransport()
        alone.on("GET", "/v1/sessions/ses_old", notFound)
        let store = await connected(["m1": alone])
        do {
            try await store.fetchSession("ses_old")
            Issue.record("no machine has the session")
        } catch {
            #expect(Store.isSessionNotFound(error), "no machine has it")
        }
        await store.disconnect(machine: "m1")
    }

    @Test func aReloadKeepsTheArchivedSessionsHeld() async throws {
        let http = FakeHTTPTransport()
        http.on("GET", "/v1/sessions/ses_old", answer: answer(session("ses_old", archived: true)))
        let store = await connected(["m1": http])
        store.apply(sessionEvent(1, session("ses_1")), from: "m1")
        store.apply(sessionEvent(2, session("ses_2")), from: "m1")
        try await store.fetchSession("ses_old")

        store.apply(.reload(sessions: [session("ses_1")], cursor: 5), from: "m1")

        #expect(store.session("ses_old") != nil)
        #expect(store.session("ses_1") != nil)
        #expect(store.session("ses_2") == nil, "a session no longer listed was archived or deleted")
        await store.disconnect(machine: "m1")
    }

    @Test func aReloadReadsAgainTheArchivedSessionsHeld() async throws {
        let http = FakeHTTPTransport()
        http.on("GET", "/v1/sessions/ses_old", answer: answer(session("ses_old", updated: 1, archived: true)))
        http.on("GET", "/v1/sessions/ses_gone", answer: answer(session("ses_gone", updated: 1, archived: true)))
        let store = await connected(["m1": http])
        try await store.fetchSession("ses_old")
        try await store.fetchSession("ses_gone")
        // While the app was away, one changed and the other was deleted.
        http.on("GET", "/v1/sessions/ses_old", answer: answer(session("ses_old", updated: 2, archived: true)))
        http.on("GET", "/v1/sessions/ses_gone") { _ in
            let envelope = Hubloo_V1_Error.with { $0.code = "SESSION_NOT_FOUND" }
            return HTTPResponse(status: 404, headers: [:], body: try envelope.serializedData())
        }

        store.apply(.reload(sessions: [], cursor: 5), from: "m1")

        await eventually("the archived sessions read again") {
            store.session("ses_old")?.updateTime.seconds == 2 && store.session("ses_gone") == nil
        }
        await store.disconnect(machine: "m1")
    }

    @Test func aSessionReadKeepsAMoreRecentOneHeld() {
        let older = session("ses_1", updated: 1)
        let newer = session("ses_1", updated: 2)
        #expect(Store.isNewer(newer, than: older))
        #expect(!Store.isNewer(older, than: newer))
        #expect(!Store.isNewer(newer, than: newer))
        #expect(Store.isNewer(older, than: nil))
    }

    @Test func theEventsOfAnArchivedSessionNotHeldStayOut() async throws {
        let http = FakeHTTPTransport()
        http.on("GET", "/v1/sessions/ses_old", answer: answer(session("ses_old", updated: 1, archived: true)))
        let store = await connected(["m1": http])

        store.apply(sessionEvent(1, session("ses_new", archived: true)), from: "m1")
        #expect(store.session("ses_new") == nil)

        try await store.fetchSession("ses_old")
        store.apply(sessionEvent(2, session("ses_old", updated: 2, archived: true)), from: "m1")
        #expect(store.session("ses_old")?.updateTime.seconds == 2, "a session held follows its events")
        await store.disconnect(machine: "m1")
    }

    @Test func aCacheOpensWithoutItsArchivedSessionsAndForgetsThem() async {
        let cache = MemoryCache()
        try? await cache.write(
            CacheBatch(machines: [
                "m1": .init(
                    replaces: true, identity: "id_1", cursor: 4,
                    sessions: [session("ses_1"), session("ses_old", archived: true)])
            ]))

        let store = await Store.load(from: cache)

        #expect(store.session("ses_1") != nil)
        #expect(store.session("ses_old") == nil)
        await store.flushCache()
        #expect(await cache.load().machines["m1"]?.sessions.map(\.id) == ["ses_1"])
    }
}
