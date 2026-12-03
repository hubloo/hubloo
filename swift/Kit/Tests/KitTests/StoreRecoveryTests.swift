import Foundation
import Testing

@testable import Kit

/// The store when the service fails it: a page that does not come, a machine out of reach.
extension StoreTests {
    @Test func aFirstPageThatFailsLeavesTheSessionToLoadAgain() async throws {
        let store = await storeWithSession()

        await #expect(throws: (any Error).self) { try await store.loadItems(for: "ses_1") }
        #expect(store.items(for: "ses_1") == nil, "a session never loaded does not show as empty")

        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_1", at: 1)]))
        try await store.loadItems(for: "ses_1")
        #expect(store.items(for: "ses_1")?.map(\.id) == ["itm_1"])
        await store.disconnect(machine: "m1")
    }

    @Test func aPageThatFailsKeepsTheItemsHeld() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_1", at: 1)]))
        try await store.loadItems(for: "ses_1")
        http.on("GET", "/v1/sessions/ses_1/items") { _ in HTTPResponse(status: 503, headers: [:], body: Data()) }

        await #expect(throws: (any Error).self) { try await store.loadItems(for: "ses_1") }

        #expect(store.items(for: "ses_1")?.map(\.id) == ["itm_1"])
        await store.disconnect(machine: "m1")
    }

    @Test func anOlderPageThatFailsIsOfferedAgain() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_5", at: 5)], hasMore: true))
        try await store.loadItems(for: "ses_1")
        http.on("GET", "/v1/sessions/ses_1/items") { _ in HTTPResponse(status: 503, headers: [:], body: Data()) }

        await #expect(throws: (any Error).self) { try await store.loadOlderItems(for: "ses_1") }
        #expect(store.hasOlderItems(for: "ses_1"))

        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_4", at: 4)]))
        try await store.loadOlderItems(for: "ses_1")
        #expect(store.items(for: "ses_1")?.map(\.id) == ["itm_4", "itm_5"])
        #expect(!store.hasOlderItems(for: "ses_1"))
        await store.disconnect(machine: "m1")
    }

    @Test func anOlderPageHoldingAnItemTwicePutsItOnce() async throws {
        let store = await storeWithSession()
        http.on(
            "GET", "/v1/sessions/ses_1/items",
            answer: page([item("itm_5", at: 5), item("itm_6", at: 6)], hasMore: true))
        try await store.loadItems(for: "ses_1")
        // A page reaching the items held merges into them, item by item; one that holds an id
        // twice, at two positions, puts it once, the later replacing the earlier.
        http.on(
            "GET", "/v1/sessions/ses_1/items",
            answer: page([
                item("itm_2", at: 2), item("itm_3", at: 3), item("itm_2", at: 4, text: "again"), item("itm_6", at: 6),
            ]))

        try await store.loadOlderItems(for: "ses_1")

        #expect(store.items(for: "ses_1")?.map(\.id) == ["itm_2", "itm_3", "itm_5", "itm_6"])
        #expect(store.items(for: "ses_1")?.first?.agentText.text == "again")
        await store.disconnect(machine: "m1")
    }

    @Test func aMachineReachedAgainShowsWhatItHoldsWithoutWaitingForItsDelay() async {
        let stream = FakeStreamTransport()
        stream.queueFailure()
        stream.queue(cursor: 1000)
        http.on(
            "GET", "/v1/sessions",
            answer: Hubloo_V1_ListSessionsResponse.with {
                $0.sessions = [session("ses_2")]
                $0.cursor = 1000
            })
        let store = makeStore()
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: stream)
        await eventually("the delay before a retry") { !sleeper.pending.isEmpty }
        await eventually("reconnecting") { isWaiting(store.connectionState(of: "m1"), attempt: 1) }

        await store.reconnectNow()

        await eventually("live") { store.connectionState(of: "m1") == .live }
        #expect(store.sessions().map(\.id) == ["ses_2"])
        #expect(stream.attempts == 2)
        await store.disconnect(machine: "m1")
    }

    @Test func aMachineRetriedAloneLeavesTheOthersWaiting() async {
        let first = FakeStreamTransport()
        first.queueFailure()
        first.queue(cursor: 1000)
        let second = FakeStreamTransport()
        second.queueFailure()
        second.queue(cursor: 1000)
        http.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.cursor = 1000 })
        let store = makeStore()
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: first)
        await store.connect(machine: "m2", client: ServiceClient(transport: http), transport: second)
        await eventually("both waiting") { sleeper.pending.filter { $0 < SyncPolicy().handshakeTimeout }.count == 2 }

        await store.reconnectNow(machine: "m1")

        await eventually("live") { store.connectionState(of: "m1") == .live }
        #expect(isWaiting(store.connectionState(of: "m2"), attempt: 1))
        #expect(second.attempts == 1)
        await store.disconnect(machine: "m1")
        await store.disconnect(machine: "m2")
    }
}

/// Whether state waits for the next try after attempt failures in a row.
func isWaiting(_ state: ConnectionState, attempt: Int) -> Bool {
    if case .reconnecting(attempt, .some) = state { true } else { false }
}
