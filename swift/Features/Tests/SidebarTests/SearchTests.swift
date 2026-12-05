import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Observation
import SwiftProtobuf
import Testing

@testable import Sidebar

private let now = Date(timeIntervalSince1970: 1_000_000)

private func session(_ id: String, cwd: String = "/dev/api", archived: Bool = false) -> Hubloo_V1_Session {
    PreviewFixtures.session(id, "Title \(id)", cwd: cwd, state: .done, archived: archived, now: now)
}

/// folders are the folders of the user for the paths given, on the machine of the fixtures, each
/// known by its path.
private func folders(_ paths: [String]) -> FolderLookup {
    FolderLookup(
        folders: FolderList(
            folders: paths.map {
                Folder(
                    id: $0, name: FolderPath.name(of: $0) ?? $0, paths: [PreviewFixtures.machineID: $0], created: now)
            }))
}

private func sessionHit(_ id: String, title: String) -> Hubloo_V1_SearchHit {
    .with {
        $0.session = .with {
            $0.sessionID = id
            $0.title = title
        }
        $0.time = Google_Protobuf_Timestamp(date: now.addingTimeInterval(-120))
    }
}

private func itemHit(_ id: String, in sessionID: String) -> Hubloo_V1_SearchHit {
    .with {
        $0.item = .with {
            $0.itemID = id
            $0.sessionID = sessionID
            $0.sessionTitle = "Fix des webhooks"
            $0.snippet = [
                .with { $0.text = "…dans un " },
                .with {
                    $0.text = "middleware"
                    $0.match = true
                },
            ]
        }
    }
}

@Suite struct SearchResultsTests {
    @Test func groupsTheHits() {
        let hits = [
            SearchResult(machineID: "m", hit: sessionHit("a", title: "Auth en middleware")),
            SearchResult(machineID: "m", hit: itemHit("i1", in: "b")),
            SearchResult(machineID: "m", hit: sessionHit("a", title: "Auth en middleware")),
            SearchResult(machineID: "m", hit: sessionHit("z", title: "")),
            SearchResult(machineID: "m", hit: Hubloo_V1_SearchHit()),
        ]
        let results = SearchResults.grouping(
            hits, query: "middleware", sessions: [session("a", cwd: "/dev/api")], now: now)

        #expect(results.sessions.map(\.title) == ["Auth en middleware", "New session"])
        #expect(results.sessions[0].detail == [HighlightedSpan("api · 2m")])
        #expect(results.sessions[1].detail == [HighlightedSpan("2m")])
        #expect(results.conversations.map(\.target) == [.session("b")])
        #expect(
            results.conversations[0].detail == [
                HighlightedSpan("“"), HighlightedSpan("…dans un "), HighlightedSpan("middleware", isMatch: true),
                HighlightedSpan("”"),
            ])
        #expect(results.folders.isEmpty)
        #expect(results.rows.count == 3)
    }

    @Test func leadsTheHitsOfASubAgentToTheConversationOfItsSession() {
        var agent = session("agent")
        agent.parentSessionID = "a"
        var nested = session("nested")
        nested.parentSessionID = "agent"
        var orphan = session("orphan")
        orphan.parentSessionID = "gone"
        let hits = [
            SearchResult(machineID: "m", hit: itemHit("i1", in: "nested")),
            SearchResult(machineID: "m", hit: sessionHit("agent", title: "Explore the routes")),
            SearchResult(machineID: "m", hit: sessionHit("a", title: "Title a")),
            SearchResult(machineID: "m", hit: itemHit("i2", in: "orphan")),
            SearchResult(machineID: "m", hit: sessionHit("orphan", title: "Lost")),
            SearchResult(machineID: "m", hit: itemHit("i3", in: "archived")),
        ]

        let results = SearchResults.grouping(
            hits, query: "routes", sessions: [session("a"), agent, nested, orphan], now: now)

        #expect(results.sessions.map(\.id) == ["session/a"])
        #expect(results.sessions.map(\.title) == ["Title a"])
        #expect(results.conversations.map(\.target) == [.session("a"), .session("archived")])
        #expect(results.conversations.map(\.title) == ["Title a", "Fix des webhooks"])
    }

    @Test func findsOnlyTheFoldersOfTheUser() {
        let sessions = [session("a", cwd: "/Users/me/dev/api")]
        #expect(SearchResults.grouping([], query: "api", sessions: sessions, now: now, home: "/Users/me").isEmpty)
    }

    @Test func findsTheFoldersByTheirPathWithOrWithoutSessions() {
        let lookup = folders(["/Users/me/dev/api", "/Users/me/dev/landing", "/Users/me/dev/api-old"])
        let results = SearchResults.grouping(
            [], query: "DEV api", sessions: [], now: now, lookup: lookup, home: "/Users/me")
        #expect(results.folders.map(\.title) == ["api", "api-old"])
        #expect(results.folders.map(\.target) == [.folder("/Users/me/dev/api"), .folder("/Users/me/dev/api-old")])
        #expect(results.folders.map(\.detail).first == [HighlightedSpan("~/dev/api")])
        #expect(
            SearchResults.grouping([], query: "old", sessions: [], now: now, lookup: folders([]), home: "/Users/me")
                .isEmpty)
    }

    @Test func showsAFolderAtItsPathOnTheFirstMachineThatHasOne() {
        let lookup = FolderLookup(
            folders: FolderList(folders: [
                Folder(id: "api", name: "api", paths: ["box": "/aaa/api", "mac": "/Users/me/dev/api"], created: now)
            ]))

        let results = SearchResults.grouping(
            [], query: "api", sessions: [], now: now, lookup: lookup, machineIDs: ["mac", "box"], home: "/Users/me")

        #expect(results.folders.map(\.detail) == [[HighlightedSpan("~/dev/api")]])
    }

    @Test func findsAFolderByItsNameNotByTheHomeFolder() {
        let lookup = folders(["/Users/me/dev/Café", "/srv/me/box"])
        #expect(
            SearchResults.grouping([], query: "cafe", sessions: [], now: now, lookup: lookup, home: "/Users/me")
                .folders.map(\.title) == ["Café"])
        #expect(
            SearchResults.grouping([], query: "me", sessions: [], now: now, lookup: lookup, home: "/Users/me")
                .folders.map(\.title) == ["box"])
        #expect(SearchResults.relativePath("/Users/me/dev/api", home: "/Users/me") == "dev/api")
        #expect(SearchResults.relativePath("/srv/api", home: "/Users/me") == "/srv/api")
    }
}

/// UnreachableTransport is a machine out of reach: its requests wait, as for a timeout, until
/// cancelled.
private struct UnreachableTransport: Transport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try await Task.sleep(for: .seconds(86_400))
        throw CancellationError()
    }
}

/// Changes counts the changes an observation saw.
private final class Changes: @unchecked Sendable {
    private let lock = NSLock()
    private var changes = 0

    var seen: Int { lock.withLock { changes } }

    func add() { lock.withLock { changes += 1 } }
}

@MainActor @Suite struct SearchModelTests {
    private func store(answering hits: [Hubloo_V1_SearchHit]) async -> (Store, FakeTransport) {
        let transport = FakeTransport()
        transport.on("GET", "/v1/search", answer: Hubloo_V1_SearchResponse.with { $0.hits = hits })
        return (await Store.connected(machine: "m", transport: transport), transport)
    }

    @Test func searchesWhatTheUserTyped() async {
        let (store, transport) = await store(answering: [sessionHit("a", title: "Auth"), itemHit("i", in: "b")])
        let model = SearchModel(pause: .zero, now: { now })
        model.query = " auth "

        await model.run(in: store)

        #expect(model.results.rows.map(\.title) == ["Auth", "Fix des webhooks"])
        #expect(model.searchedQuery == "auth")
        #expect(model.selectedRowID == "session/a")
        #expect(transport.requests.first?.path == "/v1/search?query=auth")
        model.moveSelection(.next)
        #expect(model.selectedRow?.target == .session("b"))
        model.moveSelection(.next)
        #expect(model.selectedRow?.target == .session("b"))
        await store.disconnect(machine: "m")
    }

    @Test func searchesTheQueryAsItChangesOnceAttached() async {
        let (store, transport) = await store(answering: [sessionHit("a", title: "Auth")])
        let model = SearchModel(pause: .zero, now: { now })
        model.attach(to: store)
        model.query = "a"
        model.query = "au"
        model.query = "auth"

        await model.searched()

        #expect(model.results.rows.map(\.title) == ["Auth"])
        #expect(transport.requests.map(\.path) == ["/v1/search?query=auth"], "a newer key cancels the search before")
        model.query = ""
        await model.searched()
        #expect(model.results.isEmpty)
        model.detach()
        model.query = "webhook"
        await model.searched()
        #expect(transport.requests.count == 1, "a model taken off its view searches nothing")
        await store.disconnect(machine: "m")
    }

    @Test func showsTheHitsOfAMachineWhileAnotherIsOutOfReach() async {
        let (store, _) = await store(answering: [sessionHit("a", title: "Auth")])
        await store.connect(
            machine: "box", client: ServiceClient(transport: UnreachableTransport()),
            transport: OfflineStreamTransport())
        let model = SearchModel(pause: .zero, now: { now })
        model.attach(to: store)

        model.query = "auth"

        await eventually("the hits of the machine that answered") { model.results.rows.map(\.title) == ["Auth"] }
        #expect(model.searchedQuery == "auth")
        #expect(!model.failed)
        model.detach()
        await store.disconnect(machine: "m")
        await store.disconnect(machine: "box")
    }

    @Test func theKeysChangeNothingTheViewReadsUntilTheHitsLand() async {
        let (store, _) = await store(answering: [sessionHit("a", title: "Auth")])
        let model = SearchModel(pause: .zero, now: { now })
        model.query = "auth"
        await model.run(in: store)
        // The first key of a new query takes back the hint of the one answered.
        model.query = "auth w"
        let changes = Changes()
        withObservationTracking {
            _ = (model.results, model.items, model.hint, model.failed, model.selectedRowID, model.searchedQuery)
        } onChange: {
            changes.add()
        }

        model.query = "auth we"
        model.query = "auth web"
        model.query = "auth webh"

        #expect(changes.seen == 0)
        await store.disconnect(machine: "m")
    }

    @Test func showsNothingForAnEmptyQuery() async {
        let (store, transport) = await store(answering: [sessionHit("a", title: "Auth")])
        let model = SearchModel(pause: .zero)
        model.query = "auth"
        await model.run(in: store)
        model.query = "  "

        await model.run(in: store)

        #expect(model.results.isEmpty)
        #expect(model.searchedQuery.isEmpty)
        #expect(model.selectedRowID == nil)
        #expect(model.hint == nil, "an empty search shows its field alone")
        #expect(transport.requests.count == 1)
        await store.disconnect(machine: "m")
    }

    @Test func hintsNothingWhileANewerQueryRuns() async {
        let (store, _) = await store(answering: [])
        let model = SearchModel(pause: .zero)
        #expect(model.hint == nil)
        model.query = "auth"
        #expect(model.hint == nil)

        await model.run(in: store)
        #expect(model.hint?.message == "No results")
        model.query = "auth webhook"
        #expect(model.hint == nil)
        await store.disconnect(machine: "m")
    }

    @Test func opensAHitOnTheConversationOfItsSession() async {
        let (store, _) = await store(answering: [itemHit("i", in: "b")])
        let model = SearchModel(pause: .zero, now: { now })
        model.query = "middleware"
        await model.run(in: store)
        let navigation = Navigation(selection: .session("b"))

        model.open(model.results.conversations.first, in: navigation)

        #expect(navigation.selection == .session("b"))
        #expect(navigation.mainChatRequest?.sessionID == "b", "the chat of a sub-agent open in it goes back")
        #expect(model.selectedRowID == "item/i")
        await store.disconnect(machine: "m")
    }

    @Test func opensAFolderInItsView() {
        let model = SearchModel(pause: .zero)
        let navigation = Navigation(selection: .session("b"), sidebarMode: .search)

        model.open(SearchHitRow(id: "folder/p", target: .folder("p"), title: "api", detail: []), in: navigation)

        #expect(navigation.sidebarMode == .folders)
        #expect(navigation.openFolder == "p")
        #expect(navigation.selection == .session("b"))
        #expect(navigation.mainChatRequest == nil)
    }

    @Test func saysWhenNoMachineAnswers() async {
        let store = await Store.connected(machine: "m", transport: FakeTransport())
        let model = SearchModel(pause: .zero)
        model.query = "auth"

        await model.run(in: store)

        #expect(model.failed)
        #expect(model.results.isEmpty)
        await store.disconnect(machine: "m")
    }
}
