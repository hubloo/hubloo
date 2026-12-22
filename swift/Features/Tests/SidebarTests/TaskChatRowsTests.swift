import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import Sidebar

private let now = Date(timeIntervalSince1970: 1_000_000)

private func session(_ id: String, _ role: Hubloo_V1_TaskRole = .unspecified, of taskID: String = "")
    -> Hubloo_V1_Session
{
    var session = PreviewFixtures.session(id, "Title \(id)", cwd: "/dev/api", state: .done, now: now)
    session.taskID = taskID
    session.taskRole = role
    return session
}

/// The chats of the tasks in the lists of the chats: their line, and the small chats no list shows.
@Suite struct TaskChatRowsTests {
    private let sessions = [
        session("a"), session("chat", .chat, of: "dev"), session("worker", .worker, of: "dev"),
        session("small", .panel, of: "dev"),
    ]
    private let tasks = TaskLookup(
        trees: [
            TaskTree([
                .with {
                    $0.id = "share"
                    $0.title = "Share a ride"
                },
                .with {
                    $0.id = "dev"
                    $0.title = "Title worker"
                    $0.parentID = "share"
                },
            ])
        ])

    private func snapshot(tasks: TaskLookup, groups: ChatGroups = ChatGroups()) -> SidebarSnapshot {
        let folders = FolderList(folders: [
            Folder(id: "api", name: "api", paths: [PreviewFixtures.machineID: "/dev/api"], created: now)
        ])
        return SidebarSnapshot(
            SidebarInput(
                sessions: sessions, folders: folders, order: ManualOrder(), now: now, groups: groups, tasks: tasks))
    }

    @Test func aChatOfATaskShowsItWhereTheFolderStands() {
        let rows = snapshot(tasks: tasks).rows
        #expect(rows["a"]?.summary.place() == MetaLine(.folder, "api"))
        #expect(rows["chat"]?.summary.place() == MetaLine(.checklist, "Share a ride › Title worker"))
        #expect(rows["worker"]?.summary.place() == MetaLine(.checklist, "Share a ride"), "its title names the task")
    }

    @Test func theListOfAFolderKeepsRoomForTheLineOfTheTask() {
        let listed = snapshot(tasks: tasks).folderSessions["api"] ?? []
        let shapes = Dictionary(listed.map { ($0.id, $0.shape) }) { $1 }
        #expect((shapes["chat"] ?? 0) == (shapes["a"] ?? 0))
        #expect(snapshot(tasks: tasks).rows["chat"]?.summary.place(showsFolder: false) != nil)
        #expect(snapshot(tasks: tasks).rows["a"]?.summary.place(showsFolder: false) == nil)
    }

    @Test func theTasksReadLaterChangeTheRowsOfTheirChatsAlone() {
        let before = snapshot(tasks: TaskLookup())
        #expect(before.rows["chat"]?.summary.place() == MetaLine(.folder, "api"), "the folder until they are read")
        #expect(Set(snapshot(tasks: tasks).changes(since: before).sessions) == ["chat", "worker"])
    }

    @Test func noViewListsTheSmallChatOfATask() {
        let snapshot = snapshot(tasks: tasks)
        #expect(Set(snapshot.inProgress.map(\.id)) == ["a", "chat", "worker"])
        #expect(Set(snapshot.recents.map(\.id)) == ["a", "chat", "worker"])
        #expect(Set((snapshot.folderSessions["api"] ?? []).map(\.id)) == ["a", "chat", "worker"])
        #expect(snapshot.rows["small"] == nil)
        for mode in [SidebarMode.inProgress, .recents] {
            let steps = SidebarLists.visibleSessionIDs(
                mode: mode, openFolder: nil, sessions: sessions, order: ManualOrder())
            #expect(!steps.contains("small"), "⌘↑ and ⌘↓ never land on it")
        }
    }

    @MainActor @Test func theSearchFindsTheChatsOfATaskAndNeverItsSmallChat() async {
        let transport = FakeTransport()
        let hits: [Hubloo_V1_SearchHit] = [
            .with { $0.session = .with { $0.sessionID = "chat" } },
            .with { $0.session = .with { $0.sessionID = "small" } },
            .with {
                $0.item = .with {
                    $0.itemID = "i"
                    $0.sessionID = "small"
                }
            },
        ]
        transport.on("GET", "/v1/search", answer: Hubloo_V1_SearchResponse.with { $0.hits = hits })
        let store = await Store.connected(machine: "m", transport: transport, sessions: sessions)
        let model = SearchModel(pause: .zero, now: { now })
        model.query = "ride"

        await model.run(in: store)

        #expect(model.results.rows.map(\.target) == [.session("chat")])
        await store.disconnect(machine: "m")
    }
}
