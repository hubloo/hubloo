import Foundation
import Testing

@testable import Kit

extension StoreTests {
    @Test func showsNothingOfADisconnectedMachine() async {
        let stream = FakeStreamTransport()
        let socket = stream.queue()
        http.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.cursor = 1000 })
        let store = makeStore()
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: stream)
        await eventually("live") { store.connectionState(of: "m1") == .live }

        await store.disconnect(machine: "m1")
        socket.push(event(1001, session: "ses_late"))
        await store.reconnectNow()

        #expect(store.session("ses_late") == nil)
        #expect(store.connectionStates["m1"] == nil)
    }

    @Test func showsTheNewConnectionOfAMachineConnectedAgain() async {
        let first = FakeStreamTransport()
        first.queue()
        let second = FakeStreamTransport()
        http.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.cursor = 1000 })
        let store = makeStore()
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: first)
        await eventually("live") { store.connectionState(of: "m1") == .live }

        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: second)

        await eventually("the new connection retrying") { isWaiting(store.connectionState(of: "m1"), attempt: 1) }
        await store.disconnect(machine: "m1")
    }

    @Test func tellsWhyTheStreamOfAMachineFailedUntilItIsLive() async {
        let store = makeStore()

        store.apply(.failure(.keyRefused), from: "m1")
        store.apply(.state(.reconnecting(attempt: 1, next: nil)), from: "m1")
        #expect(store.connectionFailure(of: "m1") == .keyRefused)
        #expect(store.connectionFailure(of: "m2") == nil)

        store.apply(.state(.live), from: "m1")
        #expect(store.connectionFailure(of: "m1") == nil)

        store.apply(.failure(.untrusted), from: "m1")
        await store.disconnect(machine: "m1")
        #expect(store.connectionFailure(of: "m1") == nil)
    }

    @Test func keepsTheArchivedSessionsOfAReload() async {
        let store = await storeWithSession()

        store.apply(.reload(sessions: [session("ses_1"), session("ses_old", archived: true)], cursor: 9), from: "m1")

        #expect(store.sessions().map(\.id) == ["ses_1"])
        #expect(store.sessions(includeArchived: true).count == 2)
        await store.disconnect(machine: "m1")
    }

    @Test func aPageDropsTheLiveTextOfItsItems() async throws {
        let store = await storeWithSession()
        store.apply(delta("Hel", at: 0), from: "m1")
        store.flushLive()
        store.apply(delta("lo", at: 3), from: "m1")
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_1", at: 1, text: "Hello")]))

        try await store.loadItems(for: "ses_1")
        store.flushLive()

        #expect(store.liveState(for: "ses_1").text["itm_1"] == nil)
        await store.disconnect(machine: "m1")
    }
}
