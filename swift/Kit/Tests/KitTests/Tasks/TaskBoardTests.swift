import Foundation
import Synchronization
import Testing

@testable import Kit

private func space(_ id: String, _ name: String) -> Hubloo_V1_Space {
    .with {
        $0.id = id
        $0.name = name
    }
}

private func task(_ id: String, _ title: String, in spaceID: String = "spc_1", under parent: String = "")
    -> Hubloo_V1_Task
{
    .with {
        $0.id = id
        $0.title = title
        $0.spaceID = spaceID
        $0.parentID = parent
    }
}

private func changed(_ seq: Int64, _ spaceID: String) -> SyncUpdate {
    .event(
        .with {
            $0.seq = seq
            $0.taskChanged = .with { $0.spaceID = spaceID }
        })
}

@MainActor @Suite struct TaskBoardTests {
    private let http = FakeHTTPTransport()
    private let store = Store(makeID: { "command" })

    /// lists makes the service answer spaces, and the tasks of each.
    private func lists(_ spaces: [Hubloo_V1_Space], tasks: [String: [Hubloo_V1_Task]] = [:]) {
        http.on("GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse.with { $0.spaces = spaces })
        for space in spaces {
            http.on(
                "GET", "/v1/spaces/\(space.id)/tasks",
                answer: Hubloo_V1_ListTasksResponse.with { $0.tasks = tasks[space.id] ?? [] })
        }
    }

    /// follow connects the store to the service, whose tasks it follows, and waits for them.
    private func follow() async {
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        store.followTasks(of: "m1")
        await eventually("the spaces") { store.tasks.spaces != nil }
    }

    private func reads(of path: String) -> Int {
        http.requests.count { $0.method == "GET" && $0.path == path }
    }

    private func sent(_ method: String, _ path: String) -> HTTPRequest? {
        http.requests.last { $0.method == method && $0.path == path }
    }

    @Test func tellsTheTasksThatWaitForTheUser() async {
        var (top, asking, ready) = (
            task("tsk_1", "Task"), task("tsk_2", "Asks", under: "tsk_1"), task("tsk_3", "Ready")
        )
        (top.status, asking.status, ready.status) = (.blocked, .blocked, .review)
        lists([space("spc_1", "Home")], tasks: ["spc_1": [top, asking, ready, task("tsk_4", "Other")]])

        await follow()

        #expect(store.tasks.waiting == WaitingTasks(blocked: ["tsk_2": "Asks"], toReview: ["tsk_3": "Ready"]))
    }

    @Test func readsTheSpacesAndTheirTasks() async {
        lists([space("spc_1", "Home"), space("spc_2", "Work")], tasks: ["spc_1": [task("tsk_1", "Task")]])

        await follow()

        #expect(store.tasks.machineID == "m1")
        #expect(store.tasks.spaces?.map(\.name) == ["Home", "Work"])
        #expect(store.tasks.tree(of: "spc_1")?.top.map(\.title) == ["Task"])
        #expect(store.tasks.tree(of: "spc_2")?.tasks.isEmpty == true)
        #expect(store.tasks.spaceID(of: "tsk_1") == "spc_1")
        #expect(store.tasks.spaceID(of: "tsk_2") == nil)
        await store.disconnect(machine: "m1")
        #expect(store.tasks.spaces == nil, "a machine forgotten leaves nothing")
        #expect(store.tasks.machineID == nil)
    }

    @Test func readsAgainTheSpaceThatChanged() async {
        lists([space("spc_1", "Home"), space("spc_2", "Work")])
        await follow()
        lists(
            [space("spc_1", "House"), space("spc_2", "Work")],
            tasks: ["spc_1": [task("tsk_1", "Task")], "spc_2": [task("tsk_2", "Other", in: "spc_2")]])

        store.apply(changed(2, "spc_1"), from: "m1")

        await eventually("the task") { store.tasks.tree(of: "spc_1")?.task("tsk_1") != nil }
        await eventually("the name") { store.tasks.spaces?.first?.name == "House" }
        #expect(store.tasks.tree(of: "spc_2")?.tasks.isEmpty == true, "a space that did not change is not read")
        #expect(store.cursors["m1"] == 2)
    }

    @Test func readsEverythingAgainOnceTheMachineIsBack() async {
        lists([space("spc_1", "Home")])
        await follow()
        lists([space("spc_2", "Work")])

        store.apply(.state(.live), from: "m1")

        await eventually("the other space") { store.tasks.spaces?.map(\.id) == ["spc_2"] }
        #expect(store.tasks.tree(of: "spc_1") == nil)
    }

    @Test func leavesTheChangesOfAnotherMachineAlone() async {
        lists([space("spc_1", "Home")])
        await follow()
        let before = reads(of: "/v1/spaces")

        store.apply(changed(2, "spc_1"), from: "m2")
        store.apply(.state(.live), from: "m2")
        store.followTasks(of: "m2")

        #expect(store.tasks.machineID == "m1")
        #expect(reads(of: "/v1/spaces") == before)
    }

    @Test func keepsWhatItHoldsWhenAReadFails() async {
        lists([space("spc_1", "Home")], tasks: ["spc_1": [task("tsk_1", "Task")]])
        await follow()
        http.on("GET", "/v1/spaces") { _ in throw URLError(.cannotConnectToHost) }
        let before = reads(of: "/v1/spaces")

        store.apply(changed(2, "spc_1"), from: "m1")

        await eventually("the read") { reads(of: "/v1/spaces") > before }
        #expect(store.tasks.spaces?.count == 1)
        #expect(store.tasks.tree(of: "spc_1")?.task("tsk_1") != nil)
    }

    @Test func keepsThePageShownUpToDate() async {
        lists([space("spc_1", "Home")], tasks: ["spc_1": [task("tsk_1", "Task")]])
        let comment = Hubloo_V1_TaskComment.with { $0.text = "Ready" }
        http.on("GET", "/v1/tasks/tsk_1", answer: Hubloo_V1_GetTaskResponse())
        await follow()

        await store.tasks.show("tsk_1")
        #expect(store.tasks.page(of: "tsk_1") == TaskPage())
        http.on("GET", "/v1/tasks/tsk_1", answer: Hubloo_V1_GetTaskResponse.with { $0.comments = [comment] })
        store.apply(changed(2, "spc_1"), from: "m1")

        await eventually("the comment") { store.tasks.page(of: "tsk_1")?.comments == [comment] }
        await store.tasks.show(nil)
        let before = reads(of: "/v1/tasks/tsk_1")
        store.apply(changed(3, "spc_1"), from: "m1")
        await eventually("the page forgotten") { store.tasks.page(of: "tsk_1") == nil }
        #expect(reads(of: "/v1/tasks/tsk_1") == before)
    }

    @Test func showsWhatACommandMadeAtOnce() async throws {
        lists([space("spc_1", "Home")])
        await follow()
        http.on("POST", "/v1/spaces", answer: Hubloo_V1_CreateSpaceResponse.with { $0.space = space("spc_2", "Work") })
        http.on("POST", "/v1/tasks", answer: Hubloo_V1_CreateTaskResponse.with { $0.task = task("tsk_1", "Task") })
        http.on(
            "PATCH", "/v1/tasks/tsk_1", answer: Hubloo_V1_UpdateTaskResponse.with { $0.task = task("tsk_1", "New") })
        http.on(
            "PATCH", "/v1/spaces/spc_1",
            answer: Hubloo_V1_UpdateSpaceResponse.with { $0.space = space("spc_1", "House") })

        #expect(try await store.tasks.createSpace(name: "Work") == "spc_2")
        #expect(store.tasks.spaces?.map(\.name) == ["Home", "Work"])
        try await store.tasks.renameSpace("spc_1", name: "House")
        #expect(store.tasks.spaces?.map(\.name) == ["House", "Work"])
        #expect(try await store.tasks.createTask(title: "Task", in: "spc_1") == "tsk_1")
        #expect(store.tasks.tree(of: "spc_1")?.task("tsk_1")?.title == "Task")
        try await store.tasks.updateTask("tsk_1") { $0.title = "New" }
        #expect(store.tasks.tree(of: "spc_1")?.task("tsk_1")?.title == "New")

        let created = try #require(sent("POST", "/v1/tasks"))
        #expect(try Hubloo_V1_CreateTaskRequest(serializedBytes: created.body).commandID == "command")
        let updated = try Hubloo_V1_UpdateTaskRequest(serializedBytes: #require(sent("PATCH", "/v1/tasks/tsk_1")).body)
        #expect(updated.hasTitle)
        #expect(!updated.hasStatus)
    }

    @Test func aReadBegunBeforeACommandNeverTakesBackWhatItMade() async throws {
        lists([space("spc_1", "Home")], tasks: ["spc_1": [task("tsk_1", "Task")]])
        await follow()
        let (asked, answered) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        let old = try Hubloo_V1_ListTasksResponse.with { $0.tasks = [task("tsk_1", "Task")] }.serializedData()
        http.on("GET", "/v1/spaces/spc_1/tasks") { _ in
            asked.signal()
            answered.wait()
            return HTTPResponse(status: 200, headers: [:], body: old)
        }
        http.on("POST", "/v1/tasks", answer: Hubloo_V1_CreateTaskResponse.with { $0.task = task("tsk_2", "New") })
        http.on("POST", "/v1/spaces", answer: Hubloo_V1_CreateSpaceResponse.with { $0.space = space("spc_2", "Work") })
        http.on("GET", "/v1/spaces/spc_2/tasks", answer: Hubloo_V1_ListTasksResponse())

        store.apply(changed(2, "spc_1"), from: "m1")
        await Task.detached { Self.wait(for: asked) }.value
        #expect(try await store.tasks.createTask(title: "New", in: "spc_1") == "tsk_2")
        #expect(try await store.tasks.createSpace(name: "Work") == "spc_2")
        let before = reads(of: "/v1/spaces")
        lists(
            [space("spc_1", "Home"), space("spc_2", "Work")],
            tasks: ["spc_1": [task("tsk_2", "New"), task("tsk_1", "Task")]])
        answered.signal()

        var kept = true
        await eventually("the board read again") {
            kept = kept && store.tasks.tree(of: "spc_1")?.task("tsk_2") != nil && store.tasks.spaces?.count == 2
            let isReadAgain =
                reads(of: "/v1/spaces") > before && store.tasks.tree(of: "spc_1")?.top.first?.id == "tsk_2"
            return !kept || isReadAgain
        }
        #expect(kept, "the page of a task just made never leaves under its title being typed")
    }

    private nonisolated static func wait(for semaphore: DispatchSemaphore) { semaphore.wait() }

    @Test func showsAPlaceAndADeletionAtOnce() async throws {
        lists(
            [space("spc_1", "Home"), space("spc_2", "Work")],
            tasks: ["spc_1": [task("a", "A"), task("b", "B"), task("c", "C"), task("d", "D", under: "a")]])
        await follow()
        http.on("POST", "/v1/tasks/c/place", answer: Hubloo_V1_PlaceTaskResponse())
        http.on("POST", "/v1/spaces/spc_1/place", answer: Hubloo_V1_PlaceSpaceResponse())
        http.on("DELETE", "/v1/tasks/a", answer: Hubloo_V1_DeleteTaskResponse())
        http.on("DELETE", "/v1/spaces/spc_2", answer: Hubloo_V1_DeleteSpaceResponse())

        try await store.tasks.placeTask("c", before: "a")
        #expect(store.tasks.tree(of: "spc_1")?.top.map(\.id) == ["c", "a", "b"])
        #expect(store.tasks.tree(of: "spc_1")?.subtasks(of: "a").map(\.id) == ["d"])
        try await store.tasks.placeSpace("spc_1", before: nil)
        #expect(store.tasks.spaces?.map(\.id) == ["spc_2", "spc_1"])
        try await store.tasks.deleteTask("a")
        #expect(store.tasks.tree(of: "spc_1")?.tasks.map(\.id) == ["c", "b"])
        try await store.tasks.deleteSpace("spc_2")
        #expect(store.tasks.spaces?.map(\.id) == ["spc_1"])
    }

    @Test func anOrderTheServiceRefusesGoesBack() async throws {
        lists([space("spc_1", "Home"), space("spc_2", "Work")], tasks: ["spc_1": [task("a", "A"), task("b", "B")]])
        await follow()

        await #expect(throws: APIError.self) { try await store.tasks.placeTask("b", before: "a") }
        #expect(store.tasks.tree(of: "spc_1")?.top.map(\.id) == ["a", "b"])
        await #expect(throws: APIError.self) { try await store.tasks.placeSpace("spc_2", before: "spc_1") }
        #expect(store.tasks.spaces?.map(\.id) == ["spc_1", "spc_2"])
    }

    @Test func aTaskMovedShowsItsStatusBeforeTheServiceAnswers() async throws {
        lists([space("spc_1", "Home")], tasks: ["spc_1": [task("a", "A"), task("b", "B")]])
        await follow()
        var moved = task("a", "A")
        moved.status = .running
        let answer = try Hubloo_V1_UpdateTaskResponse.with { $0.task = moved }.serializedData()
        let answered = DispatchSemaphore(value: 0)
        http.on("PATCH", "/v1/tasks/a") { _ in
            answered.wait()
            return HTTPResponse(status: 200, headers: [:], body: answer)
        }

        let sending = Task { try await store.tasks.moveTask("a", to: .running) }
        await eventually("the command") { sent("PATCH", "/v1/tasks/a") != nil }
        #expect(store.tasks.tree(of: "spc_1")?.task("a")?.status == .running)
        answered.signal()
        try await sending.value

        #expect(store.tasks.tree(of: "spc_1")?.task("a")?.status == .running)
        #expect(store.tasks.tree(of: "spc_1")?.top.map(\.id) == ["a", "b"], "in the order of the service")
    }

    @Test func aStatusTheServiceRefusesGoesBack() async throws {
        lists([space("spc_1", "Home")], tasks: ["spc_1": [task("a", "A"), task("b", "B")]])
        await follow()

        await #expect(throws: APIError.self) { try await store.tasks.moveTask("a", to: .done) }

        #expect(store.tasks.tree(of: "spc_1")?.task("a")?.status == .unspecified)
        #expect(store.tasks.tree(of: "spc_1")?.top.map(\.id) == ["a", "b"])
    }

    @Test func sendsWhatATaskHolds() async throws {
        lists([space("spc_1", "Home")], tasks: ["spc_1": [task("tsk_1", "Task")]])
        await follow()
        http.on("POST", "/v1/tasks/tsk_1/criteria", answer: Hubloo_V1_AddCriterionResponse())
        http.on("PATCH", "/v1/tasks/tsk_1/criteria/crt_1", answer: Hubloo_V1_UpdateCriterionResponse())
        http.on("DELETE", "/v1/tasks/tsk_1/criteria/crt_1", answer: Hubloo_V1_DeleteCriterionResponse())
        http.on("POST", "/v1/tasks/tsk_1/comments", answer: Hubloo_V1_AddCommentResponse())
        http.on("POST", "/v1/tasks/tsk_1/artefacts", answer: Hubloo_V1_AddLinkResponse())
        http.on("POST", "/v1/tasks/tsk_1/artefacts/file", answer: Hubloo_V1_Artefact())
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Map & more.png")
        try Data("bytes".utf8).write(to: file)

        try await store.tasks.addCriterion("Met", to: "tsk_1")
        try await store.tasks.updateCriterion("crt_1", of: "tsk_1", done: true)
        try await store.tasks.deleteCriterion("crt_1", of: "tsk_1")
        try await store.tasks.addComment("Hello", to: "tsk_1")
        try await store.tasks.addLink("https://hubloo.com", to: "tsk_1")
        try await store.tasks.addFile(at: file, to: "tsk_1")

        let criterion = try Hubloo_V1_UpdateCriterionRequest(
            serializedBytes: #require(sent("PATCH", "/v1/tasks/tsk_1/criteria/crt_1")).body)
        #expect(criterion.done)
        #expect(!criterion.hasText)
        let upload = try #require(http.requests.last)
        #expect(upload.path == "/v1/tasks/tsk_1/artefacts/file?name=Map%20%26%20more.png&command_id=command")
        #expect(upload.body == Data("bytes".utf8))
    }

    @Test func aCommandTheServiceRefusesChangesNothing() async throws {
        lists([space("spc_1", "Home")], tasks: ["spc_1": [task("tsk_1", "Task")]])
        await follow()

        await #expect(throws: APIError.self) { try await store.tasks.updateTask("tsk_1") { $0.title = "" } }

        #expect(store.tasks.tree(of: "spc_1")?.task("tsk_1")?.title == "Task")
    }

    @Test func aCommandNeedsAMachine() async {
        await #expect(throws: StoreError.unknownMachine("")) { try await store.tasks.createSpace(name: "Home") }
    }
}
