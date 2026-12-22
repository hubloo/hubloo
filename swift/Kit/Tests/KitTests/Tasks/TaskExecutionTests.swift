import Foundation
import Testing

@testable import Kit

private func task(_ execution: Hubloo_V1_TaskExecutionState? = nil) -> Hubloo_V1_Task {
    .with {
        $0.id = "tsk_1"
        $0.spaceID = "spc_1"
        if let execution { $0.execution.state = execution }
    }
}

@MainActor @Suite struct TaskExecutionTests {
    private let http = FakeHTTPTransport()
    private let store = Store(makeID: { "command" })

    /// follow connects the store to a service that holds one task, and waits for it.
    private func follow() async {
        http.on(
            "GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse.with { $0.spaces = [.with { $0.id = "spc_1" }] })
        http.on("GET", "/v1/spaces/spc_1/tasks", answer: Hubloo_V1_ListTasksResponse.with { $0.tasks = [task()] })
        http.on("GET", "/v1/tasks/tsk_1", answer: Hubloo_V1_GetTaskResponse())
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        store.followTasks(of: "m1")
        await eventually("the spaces") { store.tasks.spaces != nil }
    }

    private func prepared(for machineID: String) -> PreparedSnapshot {
        var settings = AppSettings()
        settings.sessions.model = "claude-opus-5-5"
        return PreparedSnapshot(
            machineID: machineID, snapshot: SessionSettingsBuilder.build(from: settings, secrets: SessionSecrets()))
    }

    private var state: Hubloo_V1_TaskExecutionState? {
        store.tasks.tree(of: "spc_1")?.task("tsk_1")?.execution.state
    }

    @Test func startsWithThePreparedSettingsThenPausesAndResumes() async throws {
        await follow()
        http.on(
            "POST", "/v1/tasks/tsk_1/execution",
            answer: Hubloo_V1_StartExecutionResponse.with { $0.task = task(.running) })
        http.on(
            "POST", "/v1/tasks/tsk_1/execution/pause",
            answer: Hubloo_V1_PauseExecutionResponse.with { $0.task = task(.paused) })
        http.on(
            "POST", "/v1/tasks/tsk_1/execution/resume",
            answer: Hubloo_V1_ResumeExecutionResponse.with { $0.task = task(.running) })

        try await store.tasks.startExecution(of: "tsk_1", mode: .agents, settings: prepared(for: "m1"))

        #expect(state == .running, "what the service answered shows at once")
        let request = try Hubloo_V1_StartExecutionRequest(serializedBytes: #require(http.requests.last).body)
        #expect(request.mode == .agents)
        #expect(request.settings.model == "claude-opus-5-5")
        #expect(request.commandID == "command")
        try await store.tasks.pauseExecution(of: "tsk_1")
        #expect(state == .paused)
        try await store.tasks.resumeExecution(of: "tsk_1")
        #expect(state == .running)
    }

    @Test func sendsNoSettingsPreparedForAnotherMachine() async {
        await follow()

        await #expect(throws: StoreError.preparedForAnotherMachine("m1")) {
            try await store.tasks.startExecution(of: "tsk_1", mode: .chat, settings: prepared(for: "m2"))
        }

        #expect(!http.requests.contains { $0.method == "POST" })
    }

    @Test func aRefusedStartChangesNothing() async {
        await follow()

        await #expect(throws: APIError.self) {
            try await store.tasks.startExecution(of: "tsk_1", mode: .chat, settings: prepared(for: "m1"))
        }

        #expect(store.tasks.tree(of: "spc_1")?.task("tsk_1")?.hasExecution == false)
    }

    @Test func readsTheIntentionWhileTheWindowShowsIt() async {
        await follow()
        http.on(
            "GET", "/v1/tasks/tsk_1/intention",
            answer: Hubloo_V1_GetIntentionResponse.with { $0.document = "# Share a ride" })

        await store.tasks.show("tsk_1")
        #expect(store.tasks.intention(of: "tsk_1") == nil, "the page of the task needs no document")
        await store.tasks.show("tsk_1", intention: true)
        #expect(store.tasks.intention(of: "tsk_1") == "# Share a ride")

        http.on(
            "GET", "/v1/tasks/tsk_1/intention",
            answer: Hubloo_V1_GetIntentionResponse.with { $0.document = "# Share a trip" })
        store.tasks.changed("spc_1")
        await eventually("the document written again") { store.tasks.intention(of: "tsk_1") == "# Share a trip" }
    }
}

/// The small chats of the tasks, which the store holds and no list shows.
@MainActor @Suite struct SmallChatTests {
    private func session(
        _ id: String, role: Hubloo_V1_TaskRole = .panel, task: String = "tsk_1", made: Int64 = 1, archived: Bool = false
    ) -> Hubloo_V1_Session {
        .with {
            $0.id = id
            $0.machineID = "m1"
            $0.taskID = task
            $0.taskRole = role
            $0.archived = archived
            $0.createTime = .with { $0.seconds = made }
            $0.updateTime = .with { $0.seconds = made }
        }
    }

    @Test func noListHoldsTheSmallChatOfATask() {
        let store = Store(
            snapshot: StoreSnapshot(machines: [
                "m1": .init(sessions: [session("chat", role: .chat), session("small")])
            ]))
        #expect(store.sessions().map(\.id) == ["chat"])
        #expect(store.sessions(includeArchived: true).count == 2)
        #expect(store.smallChatID(of: "tsk_1") == "small")
        #expect(store.smallChatID(of: "tsk_2") == nil)
    }

    @Test func followsTheSmallChatOfATask() {
        let store = Store()
        #expect(store.smallChatID(of: "tsk_1") == nil)

        store.apply(sessionEvent(1, session("small")), from: "m1")
        #expect(store.smallChatID(of: "tsk_1") == "small")
        #expect(store.sessions().isEmpty)

        store.apply(sessionEvent(2, session("later", made: 2)), from: "m1")
        #expect(store.smallChatID(of: "tsk_1") == "later")
        store.apply(sessionEvent(3, session("later", made: 2, archived: true)), from: "m1")
        #expect(store.smallChatID(of: "tsk_1") == "small", "an archived one gives its place back")

        store.apply(sessionEvent(4, session("small", role: .unspecified, task: "")), from: "m1")
        #expect(store.smallChatID(of: "tsk_1") == nil, "its task was deleted")
    }

    @Test func notifiesNothingOfTheSmallChatOfATask() {
        var planner = NotificationPlanner()
        var working = session("small")
        working.state = .working
        var waiting = working
        waiting.state = .waiting
        _ = planner.receive(change(working, waiting), context: NotificationContext())
        #expect(planner.flush(NotificationContext()).isEmpty)

        (working.taskRole, waiting.taskRole) = (.chat, .chat)
        _ = planner.receive(change(working, waiting), context: NotificationContext())
        #expect(planner.flush(NotificationContext()).count == 1, "a chat of a task notifies as any other")
    }

    @Test func createsASessionForItsTask() async throws {
        let http = FakeHTTPTransport()
        http.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        let store = Store()
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        let snapshot = PreparedSnapshot(
            machineID: "m1", snapshot: SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets()))

        _ = try await store.createSession(
            on: "m1", cwd: "/src", snapshot: snapshot, text: "start", task: SessionTask(id: "tsk_1", role: .panel))
        _ = try await store.createSession(on: "m1", cwd: "/src", snapshot: snapshot, text: "start")
        _ = try await store.createSession(
            on: "m1", cwd: "/src", snapshot: snapshot, text: "",
            task: SessionTask(id: "tsk_1", start: .intention, language: "fr"))

        let bodies = try http.requests.map { try Hubloo_V1_CreateSessionRequest(serializedBytes: $0.body) }
        #expect(bodies.map(\.taskID) == ["tsk_1", "", "tsk_1"])
        #expect(bodies.map(\.taskRole) == [.panel, .unspecified, .chat])
        #expect(bodies.map(\.taskStart) == [.unspecified, .unspecified, .intention])
        #expect(bodies.map(\.language) == ["", "", "fr"])
        await store.disconnect(machine: "m1")
    }
}
