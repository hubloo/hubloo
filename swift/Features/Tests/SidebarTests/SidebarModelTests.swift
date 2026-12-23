import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import SwiftProtobuf
import Synchronization
import Testing

@testable import Sidebar

private let now = Date(timeIntervalSince1970: 1_000_000)

private func session(
    _ id: String, cwd: String = "/dev/api", state: Hubloo_V1_SessionState = .done, archived: Bool = false,
    minutesAgo: Double = 0, parent: String = ""
) -> Hubloo_V1_Session {
    var session = PreviewFixtures.session(
        id, "Title \(id)", cwd: cwd, state: state, archived: archived, minutesAgo: minutesAgo,
        createdMinutesAgo: minutesAgo + 10, now: now)
    session.parentSessionID = parent
    return session
}

/// folders are the folders of the user for the paths given, on the machine of the fixtures, each
/// known by its path.
private func folders(_ paths: [String]) -> FolderList {
    FolderList(
        folders: paths.map {
            Folder(id: $0, name: FolderPath.name(of: $0) ?? $0, paths: [PreviewFixtures.machineID: $0], created: now)
        })
}

private let listed = folders(["/dev/api", "/dev/landing", "/dev/sub", "/dev/empty"])

@Suite struct SidebarSnapshotTests {
    private let sessions = [
        session("a", cwd: "/dev/api", minutesAgo: 1),
        session("b", cwd: "/dev/landing", minutesAgo: 30),
        session("c", cwd: "/dev/api", minutesAgo: 10),
        session("sub", cwd: "/dev/sub", minutesAgo: 0, parent: "a"),
    ]

    private func input(order: ManualOrder = ManualOrder()) -> SidebarInput {
        SidebarInput(sessions: sessions, folders: listed, order: order, now: now)
    }

    @Test func laysOutEveryViewAsTheListsDo() {
        var order = ManualOrder()
        order.sessions = ["b", "a"]
        let snapshot = SidebarSnapshot(input(order: order))

        #expect(snapshot.inProgress.map(\.id) == SidebarLists.inProgress(sessions, order: order).map(\.id))
        #expect(snapshot.recents.map(\.id) == SidebarLists.recents(sessions).map(\.id))
        let lookup = FolderLookup(folders: listed)
        #expect(snapshot.folders.map(\.id) == SidebarLists.folders(sessions, lookup: lookup).map(\.id))
        #expect(
            snapshot.folderSessions["/dev/api"]?.map(\.id)
                == SidebarLists.sessions(ofFolder: "/dev/api", in: sessions, order: order, lookup: lookup).map(\.id))
        #expect(snapshot.folderSessions["/dev/empty"] == [], "a folder without sessions is listed")
        #expect(
            snapshot.rows["a"]?.summary == SessionPresentation.summary(of: sessions[0], now: now, lookup: lookup))
        #expect(snapshot.rows["a"]?.actions == SessionAction.available(for: sessions[0]))
        #expect(snapshot.rows["sub"] == nil, "a sub-agent lives in the chat of its session")
        #expect(snapshot.folderOfSession["sub"] == "/dev/sub", "the open chat of a sub-agent has a folder")
        #expect(snapshot.folderNames["/dev/landing"] == "landing")
    }

    @Test func shapesARowByItsLines() throws {
        let snapshot = SidebarSnapshot(input())
        let row = try #require(snapshot.rows["a"])
        #expect(snapshot.inProgress.first { $0.id == "a" }?.shape == row.summary.lineCount(showsFolder: true))
        #expect(
            snapshot.folderSessions["/dev/api"]?.first { $0.id == "a" }?.shape
                == row.summary.lineCount(showsFolder: false))
    }

    @Test func tellsTheRowsThatChanged() {
        let before = SidebarSnapshot(input())
        var changed = sessions
        changed[1].unread = true
        let after = SidebarSnapshot(SidebarInput(sessions: changed, folders: listed, order: ManualOrder(), now: now))

        let changes = after.changes(since: before)
        #expect(changes.sessions == ["b"])
        #expect(changes.folders == ["/dev/landing"])
        #expect(changes.lists.isEmpty, "a row that changes leaves the lists as they are")
        #expect(after.changes(since: after).sessions.isEmpty)
        #expect(Set(after.changes(since: SidebarSnapshot()).sessions) == ["a", "b", "c"])
        #expect(
            after.changes(since: SidebarSnapshot()).lists
                == Set(SidebarList.allCases).subtracting([.executions]), "no agent executes a task")
    }
}

@MainActor @Suite struct SidebarModelTests {
    /// A store following machine through a scripted stream, holding sessions.
    func store(_ sessions: [Hubloo_V1_Session]) async -> (Store, ScriptedStreamTransport) {
        let store = Store(snapshot: StoreSnapshot(machines: [PreviewFixtures.machineID: .init(sessions: sessions)]))
        let transport = FakeTransport()
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = sessions })
        let stream = ScriptedStreamTransport()
        await store.connect(
            machine: PreviewFixtures.machineID, client: ServiceClient(transport: transport), transport: stream)
        await eventually("the machine live") { store.connectionState(of: PreviewFixtures.machineID) == .live }
        return (store, stream)
    }

    @Test func laysOutTheViewsOnceAttached() async {
        let (store, _) = await store([session("a", minutesAgo: 1), session("b", minutesAgo: 2)])
        let model = SidebarModel(now: { now })
        #expect(!model.isLaidOut)

        model.attach(store: store, settings: PreviewFixtures.settingsModel())

        #expect(model.isLaidOut)
        #expect(model.recents.map(\.id) == ["a", "b"])
        #expect(model.sessionRow("a")?.row.summary.title == "Title a")
        model.detach()
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    @Test func redrawsTheRowOfASessionThatChanged() async throws {
        let (store, stream) = await store([session("a", minutesAgo: 1), session("b", minutesAgo: 2)])
        let model = SidebarModel(now: { now })
        model.attach(store: store, settings: PreviewFixtures.settingsModel())
        let box = try #require(model.sessionRow("b"))
        let items = model.inProgress

        var changed = session("b", minutesAgo: 2)
        changed.unread = true
        stream.connection.pushSession(changed, seq: 1)
        await eventually("the row of b unread") { box.row.summary.status == .unread }

        #expect(box.row.summary.status == .unread)
        #expect(model.sessionRow("b") === box, "the row keeps its box")
        #expect(model.inProgress == items, "the list keeps its rows")
        model.detach()
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    @Test func listsASessionThatArrivesAndDropsOneArchived() async {
        let (store, stream) = await store([session("a", minutesAgo: 1)])
        let model = SidebarModel(now: { now })
        model.attach(store: store, settings: PreviewFixtures.settingsModel())

        stream.connection.pushSession(session("new", minutesAgo: 0), seq: 1)
        stream.connection.pushSession(session("a", archived: true, minutesAgo: 1), seq: 2)
        await eventually("the recents to hold only new") { model.recents.map(\.id) == ["new"] }

        #expect(model.recents.map(\.id) == ["new"])
        #expect(model.sessionRow("a") == nil)
        model.detach()
        await store.disconnect(machine: PreviewFixtures.machineID)
    }
}

/// Gate holds the builds of the views until opened.
private final class Gate: Sendable {
    private let open = Mutex(false)

    func release() { open.withLock { $0 = true } }

    func wait() {
        while !open.withLock({ $0 }) { usleep(1_000) }
    }
}

extension SidebarModelTests {
    @Test func followsTheStoreAgainWhenAttachedDuringABuild() async throws {
        let (store, stream) = await store([session("a", minutesAgo: 1), session("b", minutesAgo: 2)])
        let settings = PreviewFixtures.settingsModel()
        let gate = Gate()
        let model = SidebarModel(
            now: { now },
            build: { input in
                gate.wait()
                return SidebarSnapshot(input)
            })
        model.attach(store: store, settings: settings)

        var first = session("a", minutesAgo: 1)
        first.unread = true
        stream.connection.pushSession(first, seq: 1)
        await eventually("a build") { model.isBuilding }
        #expect(model.isBuilding)
        model.detach()
        model.attach(store: store, settings: settings)
        var second = session("b", minutesAgo: 2)
        second.unread = true
        stream.connection.pushSession(second, seq: 2)
        await eventually("a build after the attach") { model.isBuilding }
        gate.release()
        let box = try #require(model.sessionRow("b"))
        await eventually("the row of b unread") { box.row.summary.status == .unread }

        #expect(box.row.summary.status == .unread)
        model.detach()
        await store.disconnect(machine: PreviewFixtures.machineID)
    }
}

@Suite struct SearchItemsTests {
    @Test func listsEachGroupUnderItsTitle() {
        var results = SearchResults()
        results.sessions = [SearchHitRow(id: "session/a", target: .session("a"), title: "A", detail: [])]
        results.folders = [
            SearchHitRow(id: "folder/p", target: .folder("p"), title: "P", detail: [HighlightedSpan("~/p")])
        ]

        #expect(results.items.map(\.id) == ["header/sessions", "session/a", "header/folders", "folder/p"])
        #expect(results.items.map(\.shape) == [0, 2, 0, 1])
        #expect(SearchResults.title(ofItem: "header/folders") == "Folders")
        #expect(SearchResults.title(ofItem: "session/a") == nil)
        #expect(SearchResults.title(ofItem: "header/unknown") == nil)
    }
}
