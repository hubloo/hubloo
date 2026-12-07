import Foundation
import Observation
import SwiftProtobuf
import Synchronization
import Testing

@testable import Kit

func session(_ id: String, updated: Int64 = 0, archived: Bool = false) -> Hubloo_V1_Session {
    .with {
        $0.id = id
        $0.updateTime = .with { $0.seconds = updated }
        $0.archived = archived
        $0.state = .working
    }
}

func item(_ id: String, at position: Int64, in sessionID: String = "ses_1", text: String = "")
    -> Hubloo_V1_Item
{
    .with {
        $0.id = id
        $0.sessionID = sessionID
        $0.position = position
        $0.agentText = .with { $0.text = text }
    }
}

func userItem(_ id: String, at position: Int64, clientMessageID: String) -> Hubloo_V1_Item {
    .with {
        $0.id = id
        $0.sessionID = "ses_1"
        $0.position = position
        $0.userMessage = .with {
            $0.clientMessageID = clientMessageID
            $0.text = "hi"
        }
    }
}

func page(_ items: [Hubloo_V1_Item], hasMore: Bool = false) -> Hubloo_V1_ListItemsResponse {
    .with {
        $0.items = items
        $0.hasMore_p = hasMore
    }
}

/// A delta of text the agent wrote into itemID, offset bytes of UTF-8 into the text of the item.
func delta(_ text: String, at offset: Int, item itemID: String = "itm_1") -> SyncUpdate {
    .live(
        .with {
            $0.sessionID = "ses_1"
            $0.textDelta = .with {
                $0.itemID = itemID
                $0.text = text
                $0.offset = Int64(offset)
            }
        })
}

func sessionEvent(_ seq: Int64, _ session: Hubloo_V1_Session) -> SyncUpdate {
    .event(
        .with {
            $0.seq = seq
            $0.session = session
        })
}

func itemEvent(_ seq: Int64, _ item: Hubloo_V1_Item) -> SyncUpdate {
    .event(
        .with {
            $0.seq = seq
            $0.item = item
        })
}

@MainActor @Suite struct StoreTests {
    let http = FakeHTTPTransport()
    let sleeper = ManualSleeper()

    func makeStore(snapshot: StoreSnapshot = StoreSnapshot()) -> Store {
        Store(snapshot: snapshot, sleep: sleeper.sleep, makeID: { "msg_1" })
    }

    /// A store following machine m1 through a stream that never opens, with session ses_1.
    func storeWithSession() async -> Store {
        let store = makeStore()
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        store.apply(sessionEvent(1, session("ses_1")), from: "m1")
        return store
    }

    @Test func sortsTheSessionsByTheirLastChange() {
        let store = makeStore()
        store.apply(sessionEvent(1, session("ses_old", updated: 10)), from: "m1")
        store.apply(sessionEvent(2, session("ses_new", updated: 30)), from: "m2")
        store.apply(sessionEvent(3, session("ses_mid", updated: 20)), from: "m1")
        store.apply(sessionEvent(4, session("ses_gone", updated: 35)), from: "m1")
        store.apply(sessionEvent(5, session("ses_gone", updated: 40, archived: true)), from: "m1")

        #expect(store.sessions().map(\.id) == ["ses_new", "ses_mid", "ses_old"])
        #expect(store.sessions(includeArchived: true).first?.id == "ses_gone")
        #expect(store.machine(of: "ses_new") == "m2")
        store.apply(sessionEvent(6, session("ses_old", updated: 50)), from: "m1")
        #expect(store.sessions().first?.id == "ses_old")
    }

    @Test func forgetsADeletedSessionOfItsOwnMachineOnly() async throws {
        let store = await storeWithSession()
        store.apply(sessionEvent(2, session("ses_2")), from: "m2")
        let deleted = Hubloo_V1_Session.with {
            $0.id = "ses_1"
            $0.deleted = true
        }

        store.apply(sessionEvent(3, deleted), from: "m2")
        #expect(store.session("ses_1") != nil, "another machine does not delete it")
        store.apply(sessionEvent(4, deleted), from: "m1")
        store.apply(sessionEvent(5, deleted), from: "m1")

        #expect(store.session("ses_1") == nil)
        #expect(store.machine(of: "ses_1") == nil)
        #expect(store.sessions().map(\.id) == ["ses_2"])
        await store.disconnect(machine: "m1")
    }

    @Test func holdsTheItemsOfALoadedSessionByPosition() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_2", at: 2), item("itm_4", at: 4)]))
        store.apply(itemEvent(2, item("itm_0", at: 0)), from: "m1")
        #expect(store.items(for: "ses_1") == nil)

        try await store.loadItems(for: "ses_1")
        store.apply(itemEvent(3, item("itm_3", at: 3)), from: "m1")
        store.apply(itemEvent(4, item("itm_5", at: 5)), from: "m1")
        store.apply(itemEvent(5, item("itm_3", at: 3, text: "changed")), from: "m1")

        let items = try #require(store.items(for: "ses_1"))
        #expect(items.map(\.id) == ["itm_2", "itm_3", "itm_4", "itm_5"])
        #expect(items[1].agentText.text == "changed")
        #expect(!store.hasOlderItems(for: "ses_1"))
        await store.disconnect(machine: "m1")
    }

    @Test func pagesTheOlderItems() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/items") { request in
            let older = request.path.contains("before=10")
            let answer =
                older
                ? page([item("itm_8", at: 8), item("itm_9", at: 9)], hasMore: false)
                : page([item("itm_10", at: 10), item("itm_11", at: 11)], hasMore: true)
            return HTTPResponse(status: 200, headers: [:], body: try answer.serializedData())
        }

        try await store.loadItems(for: "ses_1")
        #expect(store.hasOlderItems(for: "ses_1"))
        try await store.loadOlderItems(for: "ses_1")

        #expect(store.items(for: "ses_1")?.map(\.position) == [8, 9, 10, 11])
        #expect(!store.hasOlderItems(for: "ses_1"))
        try await store.loadOlderItems(for: "ses_1")
        #expect(http.requests.count == 2)
        await store.disconnect(machine: "m1")
    }

    @Test func replacesItemsALatestPageDoesNotReach() async throws {
        var snapshot = StoreSnapshot()
        snapshot.machines["m1"] = .init(
            sessions: [session("ses_1")], items: ["ses_1": [item("itm_1", at: 1)]], cursor: 3)
        let store = makeStore(snapshot: snapshot)
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_50", at: 50)], hasMore: true))

        try await store.loadItems(for: "ses_1")

        #expect(store.items(for: "ses_1")?.map(\.id) == ["itm_50"])
        #expect(store.hasOlderItems(for: "ses_1"))
        await store.disconnect(machine: "m1")
    }

    @Test func coalescesTheTextDeltasUntilTheNextFrame() async {
        let store = await storeWithSession()

        store.apply(delta("Hel", at: 0), from: "m1")
        store.apply(delta("lo", at: 3), from: "m1")
        store.apply(delta(" world", at: 5), from: "m1")

        #expect(store.liveState(for: "ses_1").text.isEmpty)
        await sleeper.fire(.milliseconds(16))
        #expect(sleeper.requested.filter { $0 == .milliseconds(16) }.count == 1)
        await eventually("the flush") { store.liveState(for: "ses_1").text["itm_1"] == "Hello world" }

        store.apply(delta("!", at: 11), from: "m1")
        await sleeper.fire(.milliseconds(16))
        await eventually("the second flush") { store.liveState(for: "ses_1").text["itm_1"] == "Hello world!" }
        await store.disconnect(machine: "m1")
    }

    @Test func exposesTheTextGrowingFrameByFrameBeforeItsItemCompletes() async {
        let store = await storeWithSession()
        store.apply(itemEvent(2, item("itm_1", at: 1)), from: "m1")
        let words = ["Salut", " !", " Comment", " puis-je", " t'aider", " ?"]

        var shown = ""
        for word in words {
            store.apply(delta(word, at: shown.utf8.count), from: "m1")
            shown += word
            await sleeper.fire(.milliseconds(16))
            let expected = shown
            await eventually("the flush of \(expected.debugDescription)") {
                store.liveState(for: "ses_1").text["itm_1"] == expected
            }
        }

        store.apply(itemEvent(3, item("itm_1", at: 1, text: shown)), from: "m1")
        #expect(store.liveState(for: "ses_1").text["itm_1"] == nil)
        await store.disconnect(machine: "m1")
    }

    @Test func dropsTheLiveTextOnceTheItemArrives() async {
        let store = await storeWithSession()
        store.apply(delta("Hel", at: 0), from: "m1")
        store.flushLive()
        store.apply(delta("lo", at: 3), from: "m1")

        store.apply(itemEvent(2, item("itm_1", at: 1, text: "Hello")), from: "m1")
        store.flushLive()

        #expect(store.liveState(for: "ses_1").text["itm_1"] == nil)
        await store.disconnect(machine: "m1")
    }

    @Test func theLiveTextOfASessionRedrawsOnlyWhatReadsThatSession() async {
        let store = await storeWithSession()
        store.apply(sessionEvent(2, session("ses_2")), from: "m1")
        let otherChanged = Mutex(false)
        withObservationTracking {
            _ = store.liveState(for: "ses_2")
        } onChange: {
            otherChanged.withLock { $0 = true }
        }
        let ownChanged = Mutex(false)
        withObservationTracking {
            _ = store.liveState(for: "ses_1")
        } onChange: {
            ownChanged.withLock { $0 = true }
        }
        store.apply(delta("Hel", at: 0), from: "m1")
        store.flushLive()
        #expect(ownChanged.withLock { $0 })
        #expect(!otherChanged.withLock { $0 })
        await store.disconnect(machine: "m1")
    }

    @Test func aForgottenSessionLeavesNoLiveState() async {
        let store = await storeWithSession()
        store.apply(delta("Hel", at: 0), from: "m1")
        store.flushLive()
        #expect(store.liveSessionCount == 1)
        await store.disconnect(machine: "m1")
        #expect(store.liveSessionCount == 0)
        #expect(store.liveState(for: "ses_1").text.isEmpty)
    }

    @Test func showsTheActivityWhileTheAgentWorks() async {
        let store = await storeWithSession()
        store.apply(
            .live(
                .with {
                    $0.sessionID = "ses_1"; $0.activity = .with { $0.phase = .tool }
                }), from: "m1")
        store.flushLive()
        #expect(store.liveState(for: "ses_1").activity?.phase == .tool)

        var waiting = session("ses_1")
        waiting.state = .waiting
        store.apply(sessionEvent(2, waiting), from: "m1")

        #expect(store.liveState(for: "ses_1").activity == nil)
        await store.disconnect(machine: "m1")
    }

    @Test func showsAMessagePendingUntilItsItemArrives() async throws {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/messages", answer: Hubloo_V1_SendMessageResponse())

        try await store.sendMessage("ses_1", text: "hi")

        let body = try Hubloo_V1_SendMessageRequest(serializedBytes: try #require(http.requests.last).body)
        #expect(body.clientMessageID == "msg_1")
        #expect(store.pendingMessages(for: "ses_1").map(\.text) == ["hi"])
        store.apply(itemEvent(2, userItem("itm_1", at: 1, clientMessageID: "msg_1")), from: "m1")
        #expect(store.pendingMessages(for: "ses_1").isEmpty)
        await store.disconnect(machine: "m1")
    }

    @Test func dropsAPendingMessageTheServiceRefused() async {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/messages") { _ in HTTPResponse(status: 500, headers: [:], body: Data()) }

        await #expect(throws: APIError.self) { try await store.sendMessage("ses_1", text: "hi") }

        #expect(store.pendingMessages(for: "ses_1").isEmpty)
        await store.disconnect(machine: "m1")
    }

    @Test func createsASessionWithoutShowingItBeforeItsEvent() async throws {
        let store = makeStore()
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        http.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session = session("ses_7") })

        let id = try await store.createSession(
            on: "m1", cwd: "/src", settings: Hubloo_V1_SessionSettings(), text: "start")

        #expect(id == "ses_7")
        #expect(store.sessions().isEmpty)
        let body = try Hubloo_V1_CreateSessionRequest(serializedBytes: try #require(http.requests.last).body)
        #expect(body.clientMessageID == "msg_1")
        await #expect(throws: StoreError.unknownMachine("m9")) {
            try await store.createSession(on: "m9", cwd: "/", settings: Hubloo_V1_SessionSettings(), text: "")
        }
        await store.disconnect(machine: "m1")
    }

    @Test func reloadReplacesTheSessionsOfThatMachineOnly() async throws {
        let store = await storeWithSession()
        store.apply(sessionEvent(2, session("ses_gone")), from: "m1")
        store.apply(sessionEvent(1, session("ses_other")), from: "m2")
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_1", at: 1)]))
        try await store.loadItems(for: "ses_1")
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_1", at: 1), item("itm_2", at: 2)]))

        store.apply(.reload(sessions: [session("ses_1"), session("ses_new")], cursor: 90), from: "m1")

        #expect(Set(store.sessions().map(\.id)) == ["ses_1", "ses_new", "ses_other"])
        #expect(store.snapshot().machines["m1"]?.cursor == 90)
        await eventually("the items read again") { store.items(for: "ses_1")?.count == 2 }
        await store.disconnect(machine: "m1")
    }

    @Test func hydratesFromASnapshotAndResumesAfterItsCursor() async throws {
        var snapshot = StoreSnapshot()
        snapshot.machines["m1"] = .init(
            sessions: [session("ses_1")], items: ["ses_1": [item("itm_2", at: 2), item("itm_1", at: 1)]],
            sessionsWithOlderItems: ["ses_1"], cursor: 33)
        let store = makeStore(snapshot: snapshot)
        #expect(store.items(for: "ses_1")?.map(\.id) == ["itm_1", "itm_2"])
        #expect(store.hasOlderItems(for: "ses_1"))

        let stream = FakeStreamTransport()
        let socket = stream.queue()
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: stream)

        await eventually("live") { store.connectionState(of: "m1") == .live }
        #expect(socket.subscriptions == [33])
        socket.push(event(34, session: "ses_2"))
        await eventually("the event") { store.session("ses_2") != nil }
        let saved = store.snapshot().machines["m1"]
        #expect(saved?.cursor == 34)
        #expect(saved?.sessions.count == 2)
        #expect(saved?.items["ses_1"]?.count == 2)
        await store.disconnect(machine: "m1")
        #expect(store.sessions().isEmpty)
        #expect(store.connectionState(of: "m1") == .offline)
    }

    @Test func upsertsByPositionAndId() {
        var items = [item("a", at: 1), item("c", at: 3)]
        items.upsert(item("b", at: 2))
        items.upsert(item("d", at: 4))
        items.upsert(item("b", at: 2, text: "new"))
        #expect(items.map(\.id) == ["a", "b", "c", "d"])
        #expect(items[1].agentText.text == "new")
    }

}

/// The images of a message pending until its item arrives.
extension StoreTests {
    @Test func showsTheImagesOfAPendingMessage() async throws {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/messages", answer: Hubloo_V1_SendMessageResponse())
        let image = MessageImage(mediaType: "image/png", data: Data([1]), width: 1, height: 1, preview: Data([2]))

        try await store.sendMessage("ses_1", text: "", images: [image])

        let body = try Hubloo_V1_SendMessageRequest(serializedBytes: try #require(http.requests.last).body)
        #expect(body.images.map(\.data) == [Data([1])])
        #expect(store.pendingMessages(for: "ses_1").map(\.images) == [[image]])
        await store.disconnect(machine: "m1")
    }
}
