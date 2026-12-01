import Foundation
import Testing

@testable import Kit

/// ImportedItems serves the items of ses_1 as the service stores an imported conversation: the
/// items of the session's own agent first, then a long run of those of one sub-agent. It pages them
/// as the service does, the agent of the request alone counting.
struct ImportedItems: Sendable {
    let mainCount: Int
    let subAgentCount: Int
    /// The positions of the items of the sub-agent, when not all after those of the session's own.
    var subAgentPositions: ClosedRange<Int>?
    static let subAgent = "toolu_01Sub"

    var items: [Hubloo_V1_Item] {
        (1...(mainCount + subAgentCount)).map { position in
            var served = item("itm_\(position)", at: Int64(position))
            if subAgentPositions?.contains(position) ?? (position > mainCount) { served.agentID = Self.subAgent }
            return served
        }
    }

    /// The page answering request, read from its query.
    func answer(_ request: HTTPRequest) throws -> HTTPResponse {
        let query = Dictionary(
            uniqueKeysWithValues: (URLComponents(string: request.path)?.queryItems ?? []).map {
                ($0.name, $0.value ?? "")
            })
        let before = Int64(query["before"] ?? "") ?? 0
        let limit = Int(query["limit"] ?? "") ?? 100
        let scoped = items.filter { item in
            switch query["agent_scope"] {
            case "AGENT_SCOPE_MAIN": item.agentID.isEmpty
            case "AGENT_SCOPE_AGENT": item.agentID == query["agent_id"]
            default: true
            }
        }
        let older = scoped.filter { before == 0 || $0.position < before }
        return HTTPResponse(
            status: 200, headers: [:],
            body: try page(Array(older.suffix(limit)), hasMore: older.count > limit).serializedData())
    }
}

extension StoreTests {
    /// A store following ses_1, whose service holds the items of imported.
    func storeServing(_ imported: ImportedItems) async -> Store {
        http.on("GET", "/v1/sessions/ses_1/items") { try imported.answer($0) }
        return await storeWithSession()
    }

    @Test func pagesTheChatOfTheSessionWithoutReadingItsSubAgents() async throws {
        let imported = ImportedItems(mainCount: 250, subAgentCount: 6_400)
        let store = await storeServing(imported)

        try await store.loadItems(for: "ses_1", scope: .main)

        let latest = try #require(store.items(for: "ses_1", scope: .main))
        #expect(latest.map(\.position) == Array(151...250))
        #expect(store.hasOlderItems(for: "ses_1", scope: .main))
        #expect(store.items(for: "ses_1") == nil, "the list of every agent is not loaded")
        try await store.loadOlderItems(for: "ses_1", scope: .main)
        try await store.loadOlderItems(for: "ses_1", scope: .main)
        try await store.loadOlderItems(for: "ses_1", scope: .main)

        #expect(store.items(for: "ses_1", scope: .main)?.map(\.position) == Array(1...250))
        #expect(!store.hasOlderItems(for: "ses_1", scope: .main))
        let requests = http.requests.map(\.path)
        #expect(
            requests == [
                "/v1/sessions/ses_1/items?agent_scope=AGENT_SCOPE_MAIN",
                "/v1/sessions/ses_1/items?before=151&agent_scope=AGENT_SCOPE_MAIN",
                "/v1/sessions/ses_1/items?before=51&agent_scope=AGENT_SCOPE_MAIN",
            ], "three pages, none of the sub-agent")
        await store.disconnect(machine: "m1")
    }

    @Test func readsTheOwnItemsFromTheListOfEveryAgentUntilTheMainListLoads() async throws {
        let imported = ImportedItems(mainCount: 30, subAgentCount: 20)
        let store = await storeServing(imported)

        #expect(store.ownItems(of: "ses_1").isEmpty, "nothing held")
        try await store.loadItems(for: "ses_1")
        #expect(store.ownItems(of: "ses_1").map(\.position) == Array(1...30), "the list of every agent, filtered")
        try await store.loadItems(for: "ses_1", scope: .main)
        #expect(store.ownItems(of: "ses_1") == store.items(for: "ses_1", scope: .main))
        await store.disconnect(machine: "m1")
    }

    @Test func pagesTheChatOfASubAgentOnItsOwn() async throws {
        let imported = ImportedItems(mainCount: 250, subAgentCount: 150)
        let store = await storeServing(imported)

        try await store.loadItems(for: "ses_1", scope: .agent(ImportedItems.subAgent))
        #expect(store.items(for: "ses_1", scope: .agent(ImportedItems.subAgent))?.map(\.position) == Array(301...400))
        #expect(store.hasOlderItems(for: "ses_1", scope: .agent(ImportedItems.subAgent)))
        try await store.loadOlderItems(for: "ses_1", scope: .agent(ImportedItems.subAgent))

        #expect(store.items(for: "ses_1", scope: .agent(ImportedItems.subAgent))?.map(\.position) == Array(251...400))
        #expect(!store.hasOlderItems(for: "ses_1", scope: .agent(ImportedItems.subAgent)))
        #expect(store.items(for: "ses_1", scope: .main) == nil)
        #expect(
            http.requests.last?.path
                == "/v1/sessions/ses_1/items?before=301&agent_scope=AGENT_SCOPE_AGENT&agent_id=toolu_01Sub")
        await store.disconnect(machine: "m1")
    }

    @Test func keepsTheChatOfEveryAgentForTheCallersOfBefore() async throws {
        let imported = ImportedItems(mainCount: 250, subAgentCount: 150)
        let store = await storeServing(imported)

        try await store.loadItems(for: "ses_1")

        #expect(store.items(for: "ses_1")?.map(\.position) == Array(301...400))
        #expect(store.hasOlderItems(for: "ses_1"))
        #expect(http.requests.map(\.path) == ["/v1/sessions/ses_1/items"])
        await store.disconnect(machine: "m1")
    }

    @Test func routesTheItemsOfTheEventsToTheListsOfTheirAgent() async throws {
        let store = await storeServing(ImportedItems(mainCount: 2, subAgentCount: 2))
        try await store.loadItems(for: "ses_1", scope: .main)
        try await store.loadItems(for: "ses_1", scope: .agent(ImportedItems.subAgent))
        var sub = item("itm_6", at: 6)
        sub.agentID = ImportedItems.subAgent
        var other = item("itm_7", at: 7)
        other.agentID = "toolu_01Other"

        store.apply(itemEvent(2, item("itm_5", at: 5)), from: "m1")
        store.apply(itemEvent(3, sub), from: "m1")
        store.apply(itemEvent(4, other), from: "m1")

        #expect(store.items(for: "ses_1", scope: .main)?.map(\.id) == ["itm_1", "itm_2", "itm_5"])
        #expect(
            store.items(for: "ses_1", scope: .agent(ImportedItems.subAgent))?.map(\.id) == ["itm_3", "itm_4", "itm_6"])
        #expect(store.items(for: "ses_1", scope: .agent("toolu_01Other")) == nil, "a list not loaded stays so")
        #expect(store.items(for: "ses_1") == nil)
        await store.disconnect(machine: "m1")
    }

    @Test func keepsAnItemOfAnEventBeforeTheWindowOfAListOutOfIt() async throws {
        let store = await storeServing(ImportedItems(mainCount: 150, subAgentCount: 150))
        try await store.loadItems(for: "ses_1")
        try await store.loadItems(for: "ses_1", scope: .main)
        try await store.loadItems(for: "ses_1", scope: .agent(ImportedItems.subAgent))
        var sub = item("itm_200", at: 200, text: "changed")
        sub.agentID = ImportedItems.subAgent
        var subBefore = item("itm_160", at: 160, text: "changed")
        subBefore.agentID = ImportedItems.subAgent

        store.apply(itemEvent(2, item("itm_10", at: 10, text: "changed")), from: "m1")
        store.apply(itemEvent(3, sub), from: "m1")
        store.apply(itemEvent(4, subBefore), from: "m1")

        let main = try #require(store.items(for: "ses_1", scope: .main))
        #expect(main.map(\.position) == Array(51...150), "the page before the window brings it")
        let agent = try #require(store.items(for: "ses_1", scope: .agent(ImportedItems.subAgent)))
        #expect(agent.map(\.position) == Array(201...300))
        let all = try #require(store.items(for: "ses_1"))
        #expect(all.first?.position == 201)
        try await store.loadOlderItems(for: "ses_1", scope: .main)
        #expect(store.items(for: "ses_1", scope: .main)?.map(\.position) == Array(1...150))
        await store.disconnect(machine: "m1")
    }

    @Test func appliesAnItemOfAnEventWithinTheWindowOfAList() async throws {
        let store = await storeServing(ImportedItems(mainCount: 150, subAgentCount: 150))
        try await store.loadItems(for: "ses_1", scope: .main)

        store.apply(itemEvent(2, item("itm_60", at: 60, text: "changed")), from: "m1")
        store.apply(itemEvent(3, item("itm_301", at: 301)), from: "m1")

        let main = try #require(store.items(for: "ses_1", scope: .main))
        #expect(main.first { $0.id == "itm_60" }?.agentText.text == "changed")
        #expect(main.last?.id == "itm_301")
        await store.disconnect(machine: "m1")
    }

    @Test func keepsTheItemsOfItsAgentFromAServiceThatPagesEveryAgent() async throws {
        http.on("GET", "/v1/sessions/ses_1/items") { request in
            try ImportedItems(mainCount: 2, subAgentCount: 2).answer(
                HTTPRequest(method: request.method, path: "/v1/sessions/ses_1/items"))
        }
        let store = await storeWithSession()

        try await store.loadItems(for: "ses_1", scope: .main)

        #expect(store.items(for: "ses_1", scope: .main)?.map(\.id) == ["itm_1", "itm_2"])
        await store.disconnect(machine: "m1")
    }

    @Test func pagesBackThroughPagesOfOtherAgentsFromAServiceThatPagesEveryAgent() async throws {
        let imported = ImportedItems(mainCount: 150, subAgentCount: 250)
        http.on("GET", "/v1/sessions/ses_1/items") { request in
            // An older service reads the position and the size of the page, not the scope.
            var components = URLComponents(string: request.path)
            let kept = components?.queryItems?.filter { !$0.name.hasPrefix("agent_") }
            components?.queryItems = kept
            return try imported.answer(HTTPRequest(method: request.method, path: components?.string ?? request.path))
        }
        let store = await storeWithSession()

        try await store.loadItems(for: "ses_1", scope: .main)
        #expect(store.items(for: "ses_1", scope: .main) == [], "a whole page of the sub-agent")
        #expect(store.hasOlderItems(for: "ses_1", scope: .main))
        for _ in 0..<3 { try await store.loadOlderItems(for: "ses_1", scope: .main) }

        #expect(store.items(for: "ses_1", scope: .main)?.map(\.position) == Array(1...150))
        #expect(!store.hasOlderItems(for: "ses_1", scope: .main))
        try await store.loadOlderItems(for: "ses_1", scope: .main)
        let befores = http.requests.map {
            URLComponents(string: $0.path)?.queryItems?.first { $0.name == "before" }?.value
        }
        #expect(befores == [nil, "301", "201", "101"], "each page ends before the oldest item read")
        await store.disconnect(machine: "m1")
    }

    @Test func appliesAnItemOfAnEventAfterTheOldestItemReadFromAServiceThatPagesEveryAgent() async throws {
        // The session's own items 1 to 50 and 121 to 200, a sub-agent's in between.
        let imported = ImportedItems(mainCount: 130, subAgentCount: 70, subAgentPositions: 51...120)
        http.on("GET", "/v1/sessions/ses_1/items") { request in
            var components = URLComponents(string: request.path)
            let kept = components?.queryItems?.filter { !$0.name.hasPrefix("agent_") }
            components?.queryItems = kept
            return try imported.answer(HTTPRequest(method: request.method, path: components?.string ?? request.path))
        }
        let store = await storeWithSession()
        try await store.loadItems(for: "ses_1", scope: .main)
        #expect(store.items(for: "ses_1", scope: .main)?.first?.position == 121, "the page read from 101")

        store.apply(itemEvent(2, item("itm_10", at: 10, text: "changed")), from: "m1")
        store.apply(itemEvent(3, item("itm_110", at: 110)), from: "m1")
        try await store.loadOlderItems(for: "ses_1", scope: .main)

        let main = try #require(store.items(for: "ses_1", scope: .main))
        #expect(main.map(\.position) == Array(1...50) + [110] + Array(121...200))
        #expect(main.first { $0.id == "itm_10" }?.agentText.text == "", "the older page brings its own")
        await store.disconnect(machine: "m1")
    }

    @Test func readsEveryListOfASessionAgainWhenItsItemsAreReset() async throws {
        let store = await storeServing(ImportedItems(mainCount: 2, subAgentCount: 2))
        try await store.loadItems(for: "ses_1", scope: .main)
        try await store.loadItems(for: "ses_1", scope: .agent(ImportedItems.subAgent))
        http.on("GET", "/v1/sessions/ses_1/items") { try ImportedItems(mainCount: 3, subAgentCount: 3).answer($0) }

        store.apply(
            .event(
                .with {
                    $0.seq = 2
                    $0.session = session("ses_1")
                    $0.itemsReset = true
                }), from: "m1")

        await eventually("the lists read again") {
            store.items(for: "ses_1", scope: .main)?.count == 3
                && store.items(for: "ses_1", scope: .agent(ImportedItems.subAgent))?.count == 3
        }
        await store.disconnect(machine: "m1")
    }

    @Test func cachesThePageOfTheChatOfTheSession() async throws {
        let cache = MemoryCache()
        let store = Store(cache: cache, sleep: sleeper.sleep, makeID: { "msg_1" })
        http.on("GET", "/v1/sessions/ses_1/items") { try ImportedItems(mainCount: 150, subAgentCount: 300).answer($0) }
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        store.apply(.reload(sessions: [session("ses_1")], cursor: 1), from: "m1")
        try await store.loadItems(for: "ses_1")
        try await store.loadItems(for: "ses_1", scope: .main)
        try await store.loadItems(for: "ses_1", scope: .agent(ImportedItems.subAgent))
        await store.flushCache()

        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.itemScopes == ["ses_1": .main])
        #expect(machine.items["ses_1"]?.map(\.position) == Array(51...150))
        #expect(machine.sessionsWithOlderItems == ["ses_1"])
        let restored = Store(snapshot: await cache.load())
        #expect(restored.items(for: "ses_1", scope: .main)?.count == 100)
        #expect(restored.hasOlderItems(for: "ses_1", scope: .main))
        #expect(restored.items(for: "ses_1") == nil)
        await store.disconnect(machine: "m1")
    }
}
