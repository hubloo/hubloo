import Foundation
import Kit
import Testing

@testable import FeatureCore

@Suite struct ChatGroupsTests {
    /// ids names the groups formed g1, g2… in turn.
    private final class IDs {
        var next = 0
        func make() -> String {
            next += 1
            return "g\(next)"
        }
    }

    @Test func formsAGroupWithAChatAlone() {
        var groups = ChatGroups()
        let ids = IDs()

        #expect(groups.placement(of: "b", beside: "a", side: .trailing) == .create)
        #expect(groups.place("b", beside: "a", side: .trailing, makeID: ids.make) == .create)
        #expect(groups.groups == [ChatGroup(id: "g1", sessionIDs: ["a", "b"], active: "b")])

        groups.place("c", beside: "d", side: .leading, makeID: ids.make)
        #expect(groups.group(of: "d") == ChatGroup(id: "g2", sessionIDs: ["c", "d"], active: "c"))
    }

    @Test func growsTheGroupOfTheChat() {
        var groups = ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b"])])

        #expect(groups.placement(of: "c", beside: "a", side: .trailing) == .add)
        #expect(groups.count(placing: "c", beside: "a") == 3)
        groups.place("c", beside: "a", side: .trailing)
        #expect(groups.group(id: "g")?.sessionIDs == ["a", "c", "b"])
        groups.place("d", beside: "a", side: .leading)
        #expect(groups.group(id: "g")?.sessionIDs == ["d", "a", "c", "b"])
        #expect(groups.group(id: "g")?.activeSessionID == "d", "the chat placed is active")
    }

    @Test func movesAChatWithinItsGroup() {
        var groups = ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b", "c"])])

        #expect(groups.placement(of: "a", beside: "b", side: .leading) == .none, "already there")
        #expect(groups.placement(of: "a", beside: "a", side: .trailing) == .none, "itself")
        #expect(groups.placement(of: "a", beside: "c", side: .trailing) == .move)
        #expect(groups.count(placing: "a", beside: "c") == 3)
        groups.place("a", beside: "c", side: .trailing)
        #expect(groups.group(id: "g")?.sessionIDs == ["b", "c", "a"])
        groups.place("a", beside: "b", side: .leading)
        #expect(groups.group(id: "g")?.sessionIDs == ["a", "b", "c"])
    }

    @Test func aSessionJoiningAnotherGroupLeavesItsOwn() {
        var groups = ChatGroups([
            ChatGroup(id: "g1", sessionIDs: ["a", "b"]), ChatGroup(id: "g2", sessionIDs: ["c", "d", "e"]),
        ])

        groups.place("c", beside: "a", side: .trailing)
        #expect(groups.group(id: "g1")?.sessionIDs == ["a", "c", "b"])
        #expect(groups.group(id: "g2")?.sessionIDs == ["d", "e"])
        groups.place("d", beside: "a", side: .leading)
        #expect(groups.group(id: "g2") == nil, "a group left with one chat dissolves")
        #expect(groups.group(of: "e") == nil, "its last chat goes on alone")
        #expect(groups.group(id: "g1")?.sessionIDs == ["d", "a", "c", "b"])
    }

    @Test func aChatThatLeavesGivesItsPlaceToItsNeighbour() {
        var groups = ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b", "c"], active: "b")])

        groups.remove("b")
        #expect(groups.group(id: "g") == ChatGroup(id: "g", sessionIDs: ["a", "c"], active: "a"))
        groups.activate("a")
        groups.remove("c")
        #expect(groups.isEmpty, "a group of one dissolves")
    }

    @Test func theFirstChatLeavingGivesItsPlaceToTheOneOnItsRight() {
        let group = ChatGroup(id: "g", sessionIDs: ["a", "b", "c"], active: "a")
        #expect(group.neighbour(of: "a") == "b")
        #expect(group.neighbour(of: "c") == "b")
        #expect(group.neighbour(of: "z") == nil)
        #expect(ChatGroup(id: "g", sessionIDs: ["a"]).neighbour(of: "a") == nil)
    }

    @Test func stepsFromTheActiveChatToItsNeighbours() {
        let group = ChatGroup(id: "g", sessionIDs: ["a", "b", "c"])
        #expect(group.adjacent(to: "b", .previous) == "a")
        #expect(group.adjacent(to: "b", .next) == "c")
        #expect(group.adjacent(to: "a", .previous) == nil)
        #expect(group.adjacent(to: "c", .next) == nil)
        #expect(group.adjacent(to: "z", .next) == nil)
    }

    @Test func onlyAGroupFormedOrGrownTakesASessionIn() {
        #expect(ChatGroups.Placement.create.joins)
        #expect(ChatGroups.Placement.add.joins)
        #expect(!ChatGroups.Placement.move.joins)
        #expect(!ChatGroups.Placement.none.joins)
    }

    @Test func dissolvesAGroupWhole() {
        var groups = ChatGroups([
            ChatGroup(id: "g1", sessionIDs: ["a", "b", "c"]), ChatGroup(id: "g2", sessionIDs: ["d", "e"]),
        ])
        groups.dissolve("g1")
        #expect(groups.groups.map(\.id) == ["g2"])
        #expect(groups.sessionIDs == ["d", "e"])
    }

    @Test func activatesOnlyAChatOfAGroup() {
        var groups = ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b"])])
        groups.activate("b")
        #expect(groups.group(id: "g")?.activeSessionID == "b")
        groups.activate("z")
        #expect(groups.group(id: "g")?.activeSessionID == "b")
    }

    @Test func keepsEachSessionInOneGroupOfTwoAtLeast() {
        let groups = ChatGroups([
            ChatGroup(id: "g1", sessionIDs: ["a", "b"], active: "z"), ChatGroup(id: "g2", sessionIDs: ["b", "c"]),
            ChatGroup(id: "g3", sessionIDs: ["d"]),
        ])
        #expect(groups.groups == [ChatGroup(id: "g1", sessionIDs: ["a", "b"], active: "a")])
    }

    @Test func keepsOneGroupOfAnId() {
        let groups = ChatGroups([
            ChatGroup(id: "g", sessionIDs: ["a", "b"]), ChatGroup(id: "g", sessionIDs: ["c", "d"]),
            ChatGroup(id: "h", sessionIDs: ["", "e", ""]),
        ])
        #expect(groups.groups == [ChatGroup(id: "g", sessionIDs: ["a", "b"])])
    }

    @Test func readsEachStoredGroupOnItsOwn() throws {
        let stored = Data(
            #"{"groups":[{"id":1,"sessionIDs":"a"},{"id":"g1","sessionIDs":["a","b"]},{"id":"g1","sessionIDs":["c","d"],"activeSessionID":"c"},{"id":"g2","sessionIDs":["e","f"],"activeSessionID":"f"}]}"#
                .utf8)
        let groups = try JSONDecoder().decode(ChatGroups.self, from: stored)
        #expect(
            groups.groups == [
                ChatGroup(id: "g1", sessionIDs: ["a", "b"], active: "a"),
                ChatGroup(id: "g2", sessionIDs: ["e", "f"], active: "f"),
            ], "a broken group and a second group of an id are left out, a missing active chat is the first")
    }

    @Test func readsAStoredGroupAsItKeepsIt() throws {
        let stored = Data(
            #"{"groups":[{"id":"g1","sessionIDs":["a","a","b"],"activeSessionID":"z"},{"id":"g2","sessionIDs":["c"],"activeSessionID":"c"}]}"#
                .utf8)
        let groups = try JSONDecoder().decode(ChatGroups.self, from: stored)
        #expect(groups.groups == [ChatGroup(id: "g1", sessionIDs: ["a", "b"], active: "a")])
        #expect(try JSONDecoder().decode(ChatGroups.self, from: Data("{}".utf8)).isEmpty)

        let written = try JSONEncoder().encode(groups)
        #expect(try JSONDecoder().decode(ChatGroups.self, from: written) == groups)
    }
}

@MainActor @Suite struct NavigationGroupTests {
    @Test func opensTheGroupOfASessionOnIt() {
        let navigation = Navigation(groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b"])]))
        #expect(navigation.shownGroup == nil)
        #expect(navigation.shownSessionIDs.isEmpty)

        navigation.open("b")
        #expect(navigation.shownGroup?.id == "g")
        #expect(navigation.shownGroup?.activeSessionID == "b", "the chat clicked is active")
        #expect(navigation.shownSessionIDs == ["a", "b"])

        navigation.open("c")
        #expect(navigation.shownGroup == nil, "a session alone shows alone")
        #expect(navigation.shownSessionIDs == ["c"])
        #expect(navigation.groups.group(id: "g")?.activeSessionID == "b", "the group waits as it was left")
    }

    @Test func placesASessionBesideTheChatOpen() {
        let navigation = Navigation(selection: .session("a"))

        #expect(navigation.place("b", beside: "a", side: .trailing) == .create)
        #expect(navigation.selection == .session("b"))
        #expect(navigation.shownSessionIDs == ["a", "b"])
        #expect(navigation.place("b", beside: "a", side: .trailing) == .none)
    }

    @Test func aChatLeavingItsGroupGoesOnAlone() {
        let navigation = Navigation(
            selection: .session("b"), groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b", "c"])]))

        navigation.leaveGroup("b")
        #expect(navigation.selection == .session("a"), "its neighbour is active")
        #expect(navigation.shownSessionIDs == ["a", "c"])
        navigation.leaveGroup("c")
        #expect(navigation.selection == .session("a"), "a chat not active leaves the active one open")
        #expect(navigation.shownGroup == nil)
        #expect(navigation.groups.isEmpty)
        navigation.leaveGroup("a")
        #expect(navigation.selection == .session("a"))
    }

    @Test func theActiveChatTheUserIsDoneWithGivesItsPlaceToItsNeighbour() {
        let navigation = Navigation(
            selection: .session("b"), groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b", "c"])]))
        navigation.visibleSessionIDs = ["z", "a", "b", "c"]

        navigation.leave("b") { PreviewFixtures.session($0, $0, cwd: "/a", state: .done) }
        #expect(navigation.selection == .session("a"), "the group stays on screen")
        #expect(navigation.shownSessionIDs == ["a", "c"])
        #expect(navigation.composerFocusRequest?.sessionID == "a")
    }

    @Test func onlyTheKeysMoveTheFocusWithTheActiveChat() {
        let navigation = Navigation(
            selection: .session("a"), groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b"])]))

        navigation.activate("b")
        #expect(navigation.selection == .session("b"))
        #expect(navigation.composerFocusRequest == nil, "a click leaves the focus where it lands")
        navigation.activate("a", focus: true)
        #expect(navigation.composerFocusRequest?.sessionID == "a")
        let first = navigation.composerFocusRequest
        navigation.activate("a", focus: true)
        #expect(navigation.composerFocusRequest != first, "each request differs from the one before")
    }

    @Test func dissolvingTheGroupShownLeavesItsActiveChatOpen() {
        let navigation = Navigation(
            selection: .session("b"), groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b"])]))
        navigation.dissolveGroup("g")
        #expect(navigation.selection == .session("b"))
        #expect(navigation.shownSessionIDs == ["b"])
    }

    @Test func forgetsTheSessionsGone() {
        let navigation = Navigation(groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b", "c"])]))
        navigation.forget(["a", "z"])
        #expect(navigation.groups.group(id: "g")?.sessionIDs == ["b", "c"])
    }

    @Test func keepsTheGroupsBetweenLaunches() throws {
        let suite = "hubloo.tests.groups.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let navigation = Navigation(selection: .session("a"), defaults: defaults)
        navigation.place("b", beside: "a", side: .leading)
        navigation.open("a")
        let relaunched = Navigation(defaults: defaults)
        #expect(relaunched.groups.groups.map(\.sessionIDs) == [["b", "a"]])
        #expect(relaunched.groups.groups.first?.activeSessionID == "a", "reopened as it was left")

        relaunched.leaveGroup("b")
        #expect(defaults.object(forKey: Navigation.chatGroupsKey) == nil, "nothing kept once no group is left")
        #expect(Navigation(defaults: defaults).groups.isEmpty)
    }

    @Test func readsBrokenDefaultsAsNoGroup() throws {
        let suite = "hubloo.tests.groups.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(Data("not json".utf8), forKey: Navigation.chatGroupsKey)
        #expect(Navigation(defaults: defaults).groups.isEmpty)
    }
}
