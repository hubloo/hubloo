import DesignSystem
import FeatureCore
import Foundation
import Kit
import Testing

@testable import Sidebar

private let now = Date(timeIntervalSince1970: 1_000_000)

private func session(
    _ id: String, _ role: Hubloo_V1_TaskRole = .unspecified, of taskID: String = "", age: TimeInterval = 0,
    state: Hubloo_V1_SessionState = .waiting, unread: Bool = false
) -> Hubloo_V1_Session {
    var session = PreviewFixtures.session(
        id, "Title \(id)", cwd: "/dev/api", state: state, now: now.addingTimeInterval(-age))
    session.taskID = taskID
    session.taskRole = role
    session.unread = unread
    return session
}

/// The agents of an execution, one row of the lists of the chats, which opens their own list.
@Suite struct ExecutionRowTests {
    /// "share" is executed by agents, and holds "model", done, then "routes".
    private func tasks(_ mode: Hubloo_V1_TaskExecutionMode = .agents) -> TaskLookup {
        TaskLookup(trees: [
            TaskTree([
                .with {
                    $0.id = "share"
                    $0.title = "Share a ride"
                    $0.spaceID = "spc_1"
                    $0.execution.mode = mode
                },
                .with {
                    $0.id = "model"
                    $0.parentID = "share"
                    $0.status = .done
                },
                .with {
                    $0.id = "routes"
                    $0.parentID = "share"
                },
            ])
        ])
    }

    private let agents = [
        session("review", .reviewer, of: "share", age: 60), session("routes", .worker, of: "routes", state: .working),
        session("model", .worker, of: "model", age: 600), session("lead", .orchestrator, of: "share", age: 300),
    ]

    private func snapshot(
        _ sessions: [Hubloo_V1_Session], tasks: TaskLookup, groups: ChatGroups = ChatGroups(),
        order: [String] = []
    ) -> SidebarSnapshot {
        let folders = FolderList(folders: [
            Folder(id: "api", name: "api", paths: [PreviewFixtures.machineID: "/dev/api"], created: now)
        ])
        var manual = ManualOrder()
        manual.sessions = order
        return SidebarSnapshot(
            SidebarInput(
                sessions: sessions, folders: folders, order: manual, now: now, groups: groups,
                tasks: tasks))
    }

    @Test func theAgentsOfAnExecutionAreOneRow() throws {
        let sessions = [session("a", age: 30), session("chat", .chat, of: "share", age: 40)] + agents
        let snapshot = snapshot(sessions, tasks: tasks(), order: ["a", "model", "chat"])
        let row = SidebarRowID.execution("share")

        #expect(Set(snapshot.inProgress.map(\.id)) == ["a", "chat", row], "the chat of the user stays apart")
        #expect(snapshot.recents.map(\.id) == [row, "a", "chat"], "where its latest agent would stand")
        #expect(snapshot.folderSessions["api"]?.count { $0.id == row } == 1)
        let execution = try #require(snapshot.executionRows[row])
        #expect(execution.sessionIDs == ["lead", "model", "routes", "review"])
        #expect(execution.summary.title == "Share a ride")
        #expect(execution.summary.place() == MetaLine(.checklist, "1/2"))
        #expect(execution.summary.age == Format.age(of: now, now: now), "the one of its latest agent")
        #expect(execution.summary.status == .working)
    }

    @Test func itsRowSaysFirstWhatWaitsForTheUser() {
        var asks = session("model", .worker, of: "model")
        asks.pendingPermissions = [Hubloo_V1_PermissionRequest()]
        let snapshot = snapshot([agents[1], asks, agents[3]], tasks: tasks())
        #expect(snapshot.executionRows[SidebarRowID.execution("share")]?.summary.status == .unread)
    }

    @Test func aChatThatDoesTheSubtasksAloneIsAChat() {
        #expect(snapshot([agents[3]], tasks: tasks(.chat)).inProgress.map(\.id) == ["lead"])
        #expect(
            snapshot([agents[3]], tasks: tasks()).inProgress.map(\.id) == [SidebarRowID.execution("share")],
            "one that starts agents is their row from the start")
    }

    @Test func aGroupOfTheUserKeepsItsChats() {
        let groups = ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "model"])])
        let snapshot = snapshot([session("a")] + agents, tasks: tasks(), groups: groups)
        #expect(
            Set(snapshot.inProgress.map(\.id)) == [SidebarRowID.group("g"), SidebarRowID.execution("share")])
        #expect(snapshot.executionRows[SidebarRowID.execution("share")]?.sessionIDs.contains("model") == true)
    }

    @Test func anAgentThatWorksChangesTheRowAndNoList() {
        let before = snapshot(agents, tasks: tasks())
        var later = agents
        later[1].state = .waiting
        let changes = snapshot(later, tasks: tasks()).changes(since: before)
        #expect(changes.executions == [SidebarRowID.execution("share")])
        #expect(changes.lists.isDisjoint(with: [.inProgress, .executions]))
    }
}
