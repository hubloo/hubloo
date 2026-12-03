import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import Sidebar

private let now = Date(timeIntervalSince1970: 1_000_000)

private func session(_ id: String, cwd: String = "/dev/api", minutesAgo: Double = 0, archived: Bool = false)
    -> Hubloo_V1_Session
{
    PreviewFixtures.session(
        id, "Title \(id)", cwd: cwd, state: .done, archived: archived, minutesAgo: minutesAgo,
        createdMinutesAgo: minutesAgo + 10, now: now)
}

@Suite struct SidebarGroupTests {
    /// a, b, c, d by their manual order; d changed last, then c.
    private let sessions = [
        session("a", minutesAgo: 30), session("b", cwd: "/dev/landing", minutesAgo: 20),
        session("c", minutesAgo: 2), session("d", cwd: "/dev/landing", minutesAgo: 1),
    ]
    private let groups = ChatGroups([ChatGroup(id: "g", sessionIDs: ["d", "b"], active: "b")])

    private func snapshot(groupSessions: [Hubloo_V1_Session] = []) -> SidebarSnapshot {
        var order = ManualOrder()
        order.sessions = ["a", "b", "c", "d"]
        let folders = FolderList(folders: [
            Folder(id: "landing", name: "landing", paths: [PreviewFixtures.machineID: "/dev/landing"], created: now)
        ])
        return SidebarSnapshot(
            SidebarInput(
                sessions: sessions, folders: folders, order: order, now: now, groups: groups,
                groupSessions: groupSessions))
    }

    @Test func aGroupIsOneRowWhereItsFirstSessionStands() throws {
        let snapshot = snapshot()
        let row = SidebarRowID.group("g")

        #expect(snapshot.inProgress.map(\.id) == ["a", row, "c"])
        #expect(snapshot.recents.map(\.id) == [row, "c", "a"], "its latest session places it")
        #expect(snapshot.groupRows[row] == GroupRow(id: row, groupID: "g", count: 2, sessionIDs: ["d", "b"]))
        #expect(snapshot.rows["b"]?.groupID == "g")
        #expect(snapshot.rows["a"]?.groupID == nil)
    }

    @Test func foldersListTheSessionsOfAGroupApart() {
        #expect(snapshot().folderSessions["landing"]?.map(\.id) == ["b", "d"])
    }

    @Test func aGroupShowsItsSessionTheServiceArchived() {
        var archived = session("d", cwd: "/dev/landing", minutesAgo: 1, archived: true)
        archived.archivedAutomatically = true
        let listed = sessions.filter { $0.id != "d" }
        var order = ManualOrder()
        order.sessions = ["a", "b", "c"]
        let snapshot = SidebarSnapshot(
            SidebarInput(sessions: listed, order: order, now: now, groups: groups, groupSessions: [archived]))

        #expect(snapshot.inProgress.map(\.id) == ["a", SidebarRowID.group("g"), "c"])
        #expect(snapshot.groupRows[SidebarRowID.group("g")]?.sessionIDs == ["d", "b"])
        #expect(snapshot.rows["d"]?.groupID == "g")
    }

    @Test func theShapeOfAGroupTellsItsHeightApart() throws {
        let snapshot = snapshot()
        let shape = try #require(snapshot.inProgress.first { $0.id == SidebarRowID.group("g") }?.shape)
        let sessionShapes = Set(snapshot.inProgress.filter { $0.id != SidebarRowID.group("g") }.map(\.shape))
        #expect(!sessionShapes.contains(shape))
        let one = SessionSummary(id: "1", title: "One", age: "1m")
        let two = SessionSummary(id: "2", folder: "api", title: "Two", age: "1m")
        #expect(SidebarSnapshot.shape(of: [one, two]) == SidebarSnapshot.shape(of: [two, one]))
        #expect(SidebarSnapshot.shape(of: [one, one]) != SidebarSnapshot.shape(of: [two, two]))
        #expect(SidebarSnapshot.shape(of: [one, one]) != SidebarSnapshot.shape(of: [one, one, one]))
    }

    @Test func tellsTheGroupRowsThatChanged() {
        let before = snapshot()
        var regrouped = groups
        regrouped.place("a", beside: "d", side: .leading)
        var order = ManualOrder()
        order.sessions = ["a", "b", "c", "d"]
        let after = SidebarSnapshot(SidebarInput(sessions: sessions, order: order, now: now, groups: regrouped))

        let changes = after.changes(since: before)
        #expect(changes.groups == [SidebarRowID.group("g")])
        #expect(changes.lists.contains(.inProgress))
        #expect(after.inProgress.map(\.id) == [SidebarRowID.group("g"), "c"])
    }

    @Test func aStepOpensAGroupOnItsActiveChat() {
        let rows = ["a", SidebarRowID.group("g"), "c", SidebarRowID.group("gone")]
        #expect(SidebarFollower.sessionIDs(of: rows, groups: groups) == ["a", "b", "c"])
    }

    @Test func rowIDsTellAGroupFromASession() {
        #expect(SidebarRowID.groupID(of: SidebarRowID.group("g")) == "g")
        #expect(SidebarRowID.groupID(of: "ses_1") == nil)
    }
}

@Suite struct GroupJoinTests {
    @Test func aNewSessionJoiningAGroupLeavesItsRowWhereItStands() throws {
        let sessions = [
            session("a", minutesAgo: 30), session("b", minutesAgo: 20), session("c", minutesAgo: 10),
            session("new", minutesAgo: 0),
        ]
        var manual = ManualOrder()
        manual.sessions = ["a", "b", "c"]
        var groups = ChatGroups([ChatGroup(id: "g", sessionIDs: ["b", "c"])])
        groups.place("new", beside: "c", side: .trailing)
        #expect(
            SidebarSnapshot(SidebarInput(sessions: sessions, order: manual, now: now, groups: groups)).inProgress
                .map(\.id) == [SidebarRowID.group("g"), "a"], "a session never ordered comes on top, its group too")

        let order = try #require(
            SidebarLists.orderKeepingGroup(joinedBy: "new", groups: groups, sessions: sessions, order: manual))
        #expect(order == ["a", "b", "new", "c"])
        manual.sessions = order
        #expect(
            SidebarSnapshot(SidebarInput(sessions: sessions, order: manual, now: now, groups: groups)).inProgress
                .map(\.id) == ["a", SidebarRowID.group("g")])
    }

    @Test func aSessionBelowItsGroupChangesNoOrder() {
        let sessions = [session("a", minutesAgo: 30), session("b", minutesAgo: 20), session("c", minutesAgo: 10)]
        var manual = ManualOrder()
        manual.sessions = ["a", "b", "c"]
        var groups = ChatGroups()
        groups.place("c", beside: "a", side: .leading)
        #expect(SidebarLists.orderKeepingGroup(joinedBy: "c", groups: groups, sessions: sessions, order: manual) == nil)
        #expect(
            SidebarLists.orderKeepingGroup(joinedBy: "b", groups: groups, sessions: sessions, order: manual) == nil,
            "a session alone has no group to keep")
    }

    @Test func onlyTheTitleOfAChatOfAGroupLeavesItByADropOnTheSidebar() {
        let groups = ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b"])])
        #expect(LeaveGroupDrop.leaves("a", fromTitle: true, groups: groups))
        #expect(!LeaveGroupDrop.leaves("a", fromTitle: false, groups: groups), "a row of Projets stays in its group")
        #expect(!LeaveGroupDrop.leaves("c", fromTitle: true, groups: groups))
        #expect(!LeaveGroupDrop.leaves(nil, fromTitle: true, groups: groups))
    }
}

@Suite struct GroupOrderTests {
    @Test func aGroupMovesItsSessionsTogether() {
        let members = { (row: String) in row == "group" ? ["d", "b"] : [row] }
        let order = ManualOrdering.moving(
            ["a", "group", "c"], fromOffsets: [1], toOffset: 0, order: ["a", "b", "c", "d", "offline"],
            members: members)
        #expect(order == ["d", "b", "a", "c", "offline"])
        #expect(
            ManualOrdering.moving(["a", "group", "c"], fromOffsets: [0], toOffset: 3, order: [], members: members)
                == ["d", "b", "c", "a"])
    }
}

@MainActor @Suite struct SidebarModelGroupTests {
    @Test func followsTheGroupsOfTheNavigation() async throws {
        let sessions = [session("a", minutesAgo: 3), session("b", minutesAgo: 2), session("c", minutesAgo: 1)]
        let store = Store(snapshot: StoreSnapshot(machines: [PreviewFixtures.machineID: .init(sessions: sessions)]))
        let navigation = Navigation(selection: .session("a"))
        let model = SidebarModel(now: { now })
        model.attach(store: store, settings: PreviewFixtures.settingsModel(), navigation: navigation)
        #expect(model.recents.map(\.id) == ["c", "b", "a"])

        navigation.place("c", beside: "a", side: .trailing)
        let row = SidebarRowID.group(try #require(navigation.shownGroup?.id))
        await eventually("the row of the group") { model.groupRow(row) != nil }

        #expect(model.recents.map(\.id) == [row, "b"])
        #expect(model.groupRow(row)?.row.sessionIDs == ["a", "c"])
        navigation.leaveGroup("c")
        await eventually("the row of the group to leave") { model.groupRow(row) == nil }
        #expect(model.groupRow(row) == nil)
        #expect(model.recents.map(\.id) == ["c", "b", "a"])
        model.detach()
    }
}
