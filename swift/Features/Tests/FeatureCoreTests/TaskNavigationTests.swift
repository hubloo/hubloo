import FeatureTesting
import Foundation
import Kit
import Testing

@testable import FeatureCore

private func task(_ id: String, under parent: String = "") -> Hubloo_V1_Task {
    .with {
        $0.id = id
        $0.parentID = parent
        $0.spaceID = "spc_1"
    }
}

@MainActor @Suite struct TaskNavigationTests {
    private let tree = TaskTree([
        task("share"), task("dev", under: "share"), task("model", under: "dev"), task("alone"),
    ])

    /// defaults are defaults of their own, which nothing else reads.
    private func defaults() throws -> UserDefaults {
        let name = "com.hubloo.tests.tasks.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func theSidebarFollowsThePage() {
        let place = TaskNavigation()
        place.openSpace("spc_1")
        #expect(place.level(in: tree) == nil)
        place.open("alone")
        #expect(place.level(in: tree) == nil, "a task without sub-tasks leaves the spaces")
        place.open("dev")
        #expect(place.level(in: tree) == "dev")
        place.open("model")
        #expect(place.level(in: tree) == "dev", "a sub-task without any stays among its siblings")
        place.up(from: "dev", in: tree)
        #expect(place.place == .task("share"))
        place.up(from: "share", in: tree)
        #expect(place.place == .board)
    }

    @Test func backGoesWhereALinkLeftFromThenUp() {
        let place = TaskNavigation()
        place.openSpace("spc_1")
        place.open("share")
        place.open("model")
        place.openArtefacts(of: "model")

        #expect(place.back(in: tree))
        #expect(place.place == .task("model"))
        #expect(place.back(in: tree))
        #expect(place.place == .task("share"))
        #expect(place.back(in: tree))
        #expect(place.place == .board)
        #expect(!place.back(in: tree))

        place.open("model", remembering: false)
        #expect(place.back(in: tree))
        #expect(place.place == .task("dev"), "opened from the sidebar, a task goes back to its parent")
    }

    @Test func aDeletedTaskLeavesThePageAbove() {
        let place = TaskNavigation()
        place.openSpace("spc_1")
        place.open("model")
        place.leave("dev", in: tree)
        #expect(place.place == .task("share"))
        place.leave("alone", in: tree)
        #expect(place.place == .task("share"))
        place.settle(spaces: ["spc_1"], tree: TaskTree([task("alone")]))
        #expect(place.place == .board, "a task gone from elsewhere leaves the board")
        #expect(!place.back(in: tree))
    }

    @Test func aSpaceGoneGivesItsPlaceToTheFirst() {
        let place = TaskNavigation()
        place.settle(spaces: ["spc_1", "spc_2"], tree: nil)
        #expect(place.spaceID == "spc_1")
        place.openSpace("spc_2")
        place.settle(spaces: ["spc_1", "spc_2"], tree: nil)
        #expect(place.spaceID == "spc_2")
        place.settle(spaces: ["spc_1"], tree: nil)
        #expect(place.spaceID == "spc_1")
        place.settle(spaces: [], tree: nil)
        #expect(place.spaceID == nil)
    }

    @Test func theLastPlaceIsKept() throws {
        let defaults = try defaults()
        let place = TaskNavigation(defaults: defaults)
        #expect(!place.isShown)
        place.isShown = true
        place.openSpace("spc_2")

        let next = TaskNavigation(defaults: defaults)

        #expect(next.isShown)
        #expect(next.spaceID == "spc_2")
    }

    @Test func openingAChatLeavesTheTasks() {
        let navigation = Navigation(selection: .session("ses_1"))
        navigation.tasks.isShown = true
        #expect(navigation.shownSessionIDs.isEmpty, "no session shows, so each may notify")
        #expect(navigation.shownColumns.isEmpty)
        #expect(!navigation.canToggleInspector)
        navigation.open("ses_1")
        #expect(!navigation.tasks.isShown)
        #expect(navigation.shownSessionIDs == ["ses_1"])
        navigation.tasks.isShown = true
        navigation.startNewSession()
        #expect(!navigation.tasks.isShown)
        navigation.tasks.isShown = true
        navigation.focusSearch()
        #expect(!navigation.tasks.isShown)
    }
}

/// The chats behind the tasks, which no key nor event of theirs touches.
@MainActor @Suite struct ChatsBehindTheTasksTests {
    @Test func theChatsBehindTheTasksKeepWhatTheyShow() {
        let navigation = Navigation(selection: .session("a"))
        navigation.openDraft(machineID: nil, folder: nil)
        navigation.draftTexts["a"] = "Half a thought"

        navigation.tasks.isShown = true

        #expect(navigation.activeColumn == nil, "⌘W closes the window, never the chat beside the user does not see")
        navigation.tasks.isShown = false
        #expect(navigation.isDraftActive)
        #expect(navigation.draftTexts["a"] == "Half a thought")
    }

    @Test func theLastChatGoneLeavesTheTasksShown() {
        let navigation = Navigation(selection: .session("a"))
        navigation.tasks.isShown = true

        navigation.leave("a") { _ in nil }

        #expect(navigation.selection == .newSession)
        #expect(navigation.tasks.isShown, "the user stays on the page they work on")
    }
}

@MainActor @Suite struct NewWorkTests {
    private let transport = FakeTransport()

    private func board(spaces: [Hubloo_V1_Space]) async -> Store {
        transport.on("GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse.with { $0.spaces = spaces })
        for space in spaces {
            transport.on("GET", "/v1/spaces/\(space.id)/tasks", answer: Hubloo_V1_ListTasksResponse())
        }
        transport.on("GET", "/v1/spaces/spc_new/tasks", answer: Hubloo_V1_ListTasksResponse())
        transport.on(
            "POST", "/v1/spaces", answer: Hubloo_V1_CreateSpaceResponse.with { $0.space.id = "spc_new" })
        let store = await Store.connected(machine: "mac", transport: transport)
        store.followTasks(of: "mac")
        await eventually("the spaces") { store.tasks.spaces != nil }
        return store
    }

    private func created() -> Int {
        transport.requests.count { $0.method == "POST" && $0.path == "/v1/spaces" }
    }

    @Test func aNewTaskOpensWithItsNameToType() async {
        let store = await board(spaces: [.with { $0.id = "spc_1" }])
        transport.on(
            "POST", "/v1/tasks",
            answer: Hubloo_V1_CreateTaskResponse.with {
                $0.task.id = "tsk_1"
                $0.task.spaceID = "spc_1"
            })
        let place = TaskNavigation()
        place.openSpace("spc_1")

        await NewWork.task(in: store.tasks, navigation: place)

        #expect(place.place == .task("tsk_1"))
        #expect(place.namedID == "tsk_1")
        place.endNaming()
        #expect(place.namedID == nil)
    }

    @Test func aTaskWithoutASpaceMakesOne() async {
        let store = await board(spaces: [])
        let place = TaskNavigation()

        await NewWork.task(in: store.tasks, navigation: place)

        #expect(place.spaceID == "spc_new")
        #expect(place.namedID == "spc_new")
    }

    @Test func theFirstSpaceIsMadeOnce() async throws {
        let store = await board(spaces: [])
        let name = "com.hubloo.tests.tasks.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        await NewWork.firstSpace(in: store.tasks, defaults: defaults)
        await NewWork.firstSpace(in: store.tasks, defaults: defaults)

        #expect(created() == 1)
    }

    @Test func aUserWithSpacesGetsNoFirstOne() async throws {
        let store = await board(spaces: [.with { $0.id = "spc_1" }])
        let name = "com.hubloo.tests.tasks.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        await NewWork.firstSpace(in: store.tasks, defaults: defaults)

        #expect(created() == 0)
        #expect(defaults.bool(forKey: NewWork.firstSpaceKey))
    }
}
