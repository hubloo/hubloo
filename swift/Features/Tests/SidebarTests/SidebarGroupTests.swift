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
        return SidebarSnapshot(
            SidebarInput(sessions: sessions, order: order, now: now, groups: groups, groupSessions: groupSessions))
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

    @Test func projectsListTheSessionsOfAGroupApart() {
        let snapshot = snapshot()
        let landing = ProjectIndex.key(machineID: PreviewFixtures.machineID, folder: "/dev/landing")
        #expect(snapshot.projectSessions[landing]?.map(\.id) == ["b", "d"])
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
        for _ in 0..<1_000 where model.groupRow(row) == nil {
            await Task.yield()
        }

        #expect(model.recents.map(\.id) == [row, "b"])
        #expect(model.groupRow(row)?.row.sessionIDs == ["a", "c"])
        navigation.leaveGroup("c")
        for _ in 0..<1_000 where model.groupRow(row) != nil {
            await Task.yield()
        }
        #expect(model.groupRow(row) == nil)
        #expect(model.recents.map(\.id) == ["c", "b", "a"])
        model.detach()
    }
}
