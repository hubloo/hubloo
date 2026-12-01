import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import SwiftProtobuf
import SwiftUI
import Testing

@testable import Sidebar

private let now = Date(timeIntervalSince1970: 1_000_000)

private func session(
    _ id: String, cwd: String = "/dev/api", unread: Bool = false, archived: Bool = false, minutesAgo: Double = 0,
    createdMinutesAgo: Double? = nil
) -> Hubloo_V1_Session {
    PreviewFixtures.session(
        id, "Title \(id)", cwd: cwd, state: .done, unread: unread, archived: archived, minutesAgo: minutesAgo,
        createdMinutesAgo: createdMinutesAgo, now: now)
}

/// local is the key of the local project of the folder on the machine of the fixtures.
private func local(_ folder: String) -> String {
    ProjectIndex.key(machineID: PreviewFixtures.machineID, folder: folder)
}

private func order(sessions: [String] = [], projects: [String] = []) -> ManualOrder {
    var order = ManualOrder()
    order.sessions = sessions
    order.projects = projects
    return order
}

@Suite struct SidebarListsTests {
    private let sessions = [
        session("a", cwd: "/dev/api", minutesAgo: 1, createdMinutesAgo: 50),
        session("b", cwd: "/dev/landing", minutesAgo: 30, createdMinutesAgo: 40),
        session("c", cwd: "/dev/api", minutesAgo: 10, createdMinutesAgo: 5),
        session("archived", archived: true, minutesAgo: 0, createdMinutesAgo: 0),
    ]

    @Test func listsInProgressInTheManualOrderTheNewOnTop() {
        let listed = SidebarLists.inProgress(sessions, order: order(sessions: ["b", "a"]))
        #expect(listed.map(\.id) == ["c", "b", "a"])
    }

    @Test func showsAnImportedSessionOnlyOnceRelaunched() {
        var imported = session("imported", archived: true, minutesAgo: 0, createdMinutesAgo: 0)
        imported.imported = true
        var relaunched = session("relaunched", minutesAgo: 0, createdMinutesAgo: 90_000)
        relaunched.imported = true
        let all = sessions + [imported, relaunched]

        #expect(SidebarLists.inProgress(all, order: order()).map(\.id).contains("relaunched"))
        #expect(!SidebarLists.inProgress(all, order: order()).map(\.id).contains("imported"))
        #expect(!SidebarLists.recents(all).map(\.id).contains("imported"))
        #expect(SidebarLists.projects([imported], order: order()).isEmpty)
    }

    @Test func putsASessionTheAppRelaunchedOnTopAtTheTimeOfItsRelaunch() {
        var relaunched = session("relaunched", minutesAgo: 0, createdMinutesAgo: 90_000)
        relaunched.imported = true
        var order = order()
        order.relaunches["relaunched"] = now.addingTimeInterval(-3 * 60)
        let newer = session("newer", minutesAgo: 30, createdMinutesAgo: 1)

        #expect(SidebarLists.inProgress(sessions + [relaunched], order: order).map(\.id).first == "relaunched")
        let listed = SidebarLists.inProgress(sessions + [relaunched, newer], order: order).map(\.id)
        #expect(Array(listed.prefix(2)) == ["newer", "relaunched"])

        relaunched.updateTime = Google_Protobuf_Timestamp(date: now)
        #expect(SidebarLists.inProgress(sessions + [relaunched, newer], order: order).map(\.id) == listed)
    }

    @Test func leavesTheSubAgentsToTheChat() {
        var agent = session("agent", minutesAgo: 0, createdMinutesAgo: 0)
        agent.parentSessionID = "a"
        let all = sessions + [agent]
        #expect(!SidebarLists.inProgress(all, order: order()).map(\.id).contains("agent"))
        #expect(!SidebarLists.recents(all).map(\.id).contains("agent"))
    }

    @Test func listsTheRecentsByTime() {
        #expect(SidebarLists.recents(sessions).map(\.id) == ["a", "c", "b"])
    }

    @Test func listsTheProjectsInTheirManualOrder() {
        let projects = SidebarLists.projects(
            sessions, order: order(projects: [local("/dev/landing"), local("/dev/api")]))
        #expect(projects.map(\.name) == ["landing", "api"])
    }

    @Test func listsTheSessionsOfAProject() {
        let listed = SidebarLists.sessions(
            ofProject: local("/dev/api"), in: sessions, order: order(sessions: ["a", "c"]))
        #expect(listed.map(\.id) == ["a", "c"])
    }

    @Test func forgetsTheOpenProjectOnceItIsGone() {
        #expect(SidebarLists.openProject(local("/dev/api"), in: sessions) == local("/dev/api"))
        #expect(SidebarLists.openProject(local("/dev/gone"), in: sessions) == nil)
        #expect(SidebarLists.openProject(nil, in: sessions) == nil)
        let archived = [session("x", cwd: "/dev/old", archived: true)]
        #expect(SidebarLists.openProject(local("/dev/old"), in: archived) == nil)
    }

    @Test func stepsThroughWhatTheViewLists() {
        let manual = order(sessions: ["a", "b", "c"])
        #expect(
            SidebarLists.visibleSessionIDs(mode: .recents, openProject: nil, sessions: sessions, order: manual) == [
                "a", "c", "b",
            ])
        #expect(
            SidebarLists.visibleSessionIDs(
                mode: .projects, openProject: local("/dev/api"), sessions: sessions, order: manual)
                == ["a", "c"])
        #expect(
            SidebarLists.visibleSessionIDs(mode: .search, openProject: nil, sessions: sessions, order: manual) == [
                "a", "b", "c",
            ])
        #expect(
            SidebarLists.visibleSessionIDs(mode: .projects, openProject: nil, sessions: sessions, order: manual) == [
                "a", "b", "c",
            ])
    }

    @Test func selectsTheProjectOfTheOpenChat() {
        #expect(SidebarLists.selectedProject(of: "b", in: sessions) == local("/dev/landing"))
        #expect(SidebarLists.selectedProject(of: "gone", in: sessions) == nil)
        #expect(SidebarLists.selectedProject(of: nil, in: sessions) == nil)
    }
}

@MainActor @Suite struct SessionActionTests {
    @Test func offersTheActionsThatApplyToTheSession() {
        #expect(
            SessionAction.available(for: session("a", unread: true)) == [.markRead, .duplicate, .archive, .delete])
        #expect(SessionAction.available(for: session("a")) == [.duplicate, .archive, .delete])
        var working = session("a")
        working.state = .working
        #expect(SessionAction.available(for: working) == [.complete, .duplicate, .archive, .delete])
        #expect(SessionAction.allCases.allSatisfy { !$0.title.isEmpty && !$0.symbol.rawValue.isEmpty })
    }

    @Test func swipesToTheActionsThatFitTheSidebar() {
        var working = session("a", unread: true)
        working.state = .working
        #expect(SessionAction.swiped(for: working) == [.markRead, .archive, .delete])
        #expect(SessionAction.swiped(for: session("a")) == [.archive, .delete])
    }

    @Test func asksBeforeDeletingOnly() {
        #expect(SessionAction.allCases.filter(\.isDestructive) == [.delete])
    }

    @Test func sendsTheCommandToTheService() async throws {
        let transport = FakeTransport()
        for path in ["read", "complete", "archive", "delete"] {
            transport.on("POST", "/v1/sessions/a/\(path)", answer: Hubloo_V1_ArchiveSessionResponse())
        }
        transport.on(
            "POST", "/v1/sessions/a/duplicate",
            answer: Hubloo_V1_DuplicateSessionResponse.with { $0.session = session("b") })
        let store = await Store.connected(machine: "m", transport: transport, sessions: [session("a")])

        for action in SessionAction.allCases {
            try await action.perform(on: "a", in: store)
        }

        #expect(
            transport.requests.map(\.path) == [
                "/v1/sessions/a/read", "/v1/sessions/a/complete", "/v1/sessions/a/duplicate", "/v1/sessions/a/archive",
                "/v1/sessions/a/delete",
            ])
        #expect(store.session("a")?.archived == false)
        await store.disconnect(machine: "m")
    }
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

        #expect(results.sessions.map(\.title) == ["Auth en middleware", "Nouvelle session"])
        #expect(results.sessions[0].detail == [HighlightedSpan("api · 2m")])
        #expect(results.sessions[1].detail == [HighlightedSpan("2m")])
        #expect(results.conversations.map(\.target) == [.session("b")])
        #expect(
            results.conversations[0].detail == [
                HighlightedSpan("« "), HighlightedSpan("…dans un "), HighlightedSpan("middleware", isMatch: true),
                HighlightedSpan(" »"),
            ])
        #expect(results.projects.isEmpty)
        #expect(results.rows.count == 3)
    }

    @Test func findsNoProjectOfASubAgent() {
        var agent = session("agent", cwd: "/Users/me/dev/api")
        agent.parentSessionID = "a"
        #expect(SearchResults.grouping([], query: "api", sessions: [agent], now: now, home: "/Users/me").isEmpty)
    }

    @Test func findsTheProjectsByTheirFolder() {
        let sessions = [
            session("a", cwd: "/Users/me/dev/api"), session("b", cwd: "/Users/me/dev/landing"),
            session("c", cwd: "/Users/me/old", archived: true),
        ]
        let results = SearchResults.grouping([], query: "DEV api", sessions: sessions, now: now, home: "/Users/me")
        #expect(results.projects.map(\.title) == ["api"])
        #expect(results.projects.map(\.target) == [.project(local("/Users/me/dev/api"))])
        #expect(results.projects.map(\.detail) == [[HighlightedSpan("~/dev/api")]])
        #expect(SearchResults.grouping([], query: "old", sessions: sessions, now: now, home: "/Users/me").isEmpty)
    }

    @Test func findsAProjectByItsNameNotByTheHomeFolder() {
        let sessions = [session("a", cwd: "/Users/me/dev/Café"), session("b", cwd: "/srv/me/box")]
        #expect(
            SearchResults.grouping([], query: "cafe", sessions: sessions, now: now, home: "/Users/me")
                .projects.map(\.title) == ["Café"])
        #expect(
            SearchResults.grouping([], query: "me", sessions: sessions, now: now, home: "/Users/me")
                .projects.map(\.title) == ["box"])
        #expect(SearchResults.relativePath("/Users/me/dev/api", home: "/Users/me") == "dev/api")
        #expect(SearchResults.relativePath("/srv/api", home: "/Users/me") == "/srv/api")
    }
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
        #expect(model.hint?.message == "Aucun résultat")
        model.query = "auth webhook"
        #expect(model.hint == nil)
        await store.disconnect(machine: "m")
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

@Suite struct SidebarSlideTests {
    @Test func aViewFurtherRightComesInFromTheTrailingEdge() {
        let slide = SidebarSlide.between(.projects, .recents)
        #expect(slide == .forward)
        #expect(slide.insertion == .trailing)
        #expect(slide.removal == .leading)
    }

    @Test func aViewFurtherLeftComesInFromTheLeadingEdge() {
        let slide = SidebarSlide.between(.recents, .projects)
        #expect(slide == .backward)
        #expect(slide.insertion == .leading)
        #expect(slide.removal == .trailing)
    }

    @Test func theDirectionFollowsThePlacesInTheSwitcherNotTheDistance() {
        #expect(SidebarSlide.between(.inProgress, .search) == .forward)
        #expect(SidebarSlide.between(.search, .inProgress) == .backward)
        #expect(SidebarSlide.between(.search, .recents) == .backward)
    }
}

@Suite struct SidebarHintTests {
    @Test func everyListInvitesToOpenAChatWithItsShortcut() {
        for mode in [SidebarMode.inProgress, .projects, .recents] {
            let hint = SidebarHint.hint(for: mode)
            #expect(hint?.shortcut == "⌘N")
            #expect(hint?.symbol == mode.symbol)
        }
    }

    @Test func theSearchSaysNothingUntilTypedThenThatItFoundNothing() {
        #expect(SidebarHint.hint(for: .search, query: " ") == nil, "the placeholder of the field invites to type")
        #expect(SidebarHint.hint(for: .search, query: "auth")?.message == "Aucun résultat")
        #expect(SidebarHint.hint(for: .search, query: "auth")?.shortcut == nil)
    }

    @Test func aFailedSearchLeavesItsIconAlone() {
        #expect(SidebarHint.hint(for: .search, query: "auth", failed: true) == nil)
    }
}
