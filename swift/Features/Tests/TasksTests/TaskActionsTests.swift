import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import Tasks

private func running(_ state: Hubloo_V1_TaskExecutionState, _ task: Hubloo_V1_Task) -> Hubloo_V1_Task {
    var task = task
    task.execution.state = state
    return task
}

/// What the page of a task offers beside its title.
@Suite struct TaskActionsTests {
    private func actions(of id: String, in tasks: [Hubloo_V1_Task]) throws -> TaskActions {
        let tree = TaskTree(tasks)
        return TaskActions(of: try #require(tree.task(id)), in: tree)
    }

    @Test func anExecutionStartsWhileASubtaskIsToDo() throws {
        let parent = task("dev", status: .running)
        #expect(try actions(of: "dev", in: [parent]).execution == nil, "nothing to do")
        #expect(try actions(of: "dev", in: [parent, task("a", under: "dev")]).execution == .start)
        #expect(
            try actions(of: "dev", in: [parent, task("a", under: "dev", status: .done)]).execution == nil,
            "every sub-task is done")
        #expect(
            try actions(of: "dev", in: [parent, task("a", under: "dev"), task("b", under: "a")]).execution == nil,
            "a sub-task that holds some is launched from its own page")
    }

    @Test func anExecutionPausesAndResumesUntilItEnds() throws {
        let subtask = task("a", under: "dev")
        #expect(try actions(of: "dev", in: [running(.running, task("dev")), subtask]).execution == .pause)
        #expect(try actions(of: "dev", in: [running(.paused, task("dev")), subtask]).execution == .resume)
        #expect(try actions(of: "dev", in: [running(.ended, task("dev")), subtask]).execution == .start)
        #expect(try actions(of: "dev", in: [running(.UNRECOGNIZED(9), task("dev")), subtask]).execution == .start)
    }

    @Test func aTaskToReviewIsApprovedFirst() throws {
        let review = try actions(of: "dev", in: [task("dev", status: .review), task("a", under: "dev")])
        #expect(review.approves)
        #expect(review.execution == nil)
        #expect(!(try actions(of: "dev", in: [task("dev")]).approves))
    }

    @Test func theChatOpensOnceThereIsOne() throws {
        #expect(try actions(of: "dev", in: [task("dev")]).sessionID == nil)
        var chatted = task("dev")
        chatted.sessionID = "ses_1"
        #expect(try actions(of: "dev", in: [chatted]).sessionID == "ses_1")
    }

    @MainActor @Test func theCardOfASubtaskOpensItsChatElseItsPage() {
        let navigation = Navigation()
        navigation.tasks.isShown = true
        navigation.tasks.open("share")
        var chatted = task("dev", under: "share")
        chatted.sessionID = "ses_1"

        navigation.openWork(on: chatted)
        #expect(navigation.selection == .session("ses_1"))
        #expect(!navigation.tasks.isShown)
        #expect(navigation.tasks.place == .task("share"), "Escape comes back there")

        navigation.tasks.isShown = true
        navigation.openWork(on: task("routes", under: "share"))
        #expect(navigation.tasks.isShown)
        #expect(navigation.tasks.place == .task("routes"))
    }
}

/// The lines, the proofs and the links of the page of a task.
@Suite struct TaskPageLinesTests {
    @Test func anIntentionSaysWhatItWantsThenWhatItDoesNot() {
        let intention = Hubloo_V1_Task.with {
            $0.wants = ["A link", "A link"]
            $0.notWants = ["A history"]
        }
        let points = IntentionPoint.points(of: intention)
        #expect(points.map(\.text) == ["A link", "A link", "A history"])
        #expect(points.map(\.isWanted) == [true, true, false])
        #expect(Set(points.map(\.id)).count == 3, "two lines of the same words are two lines")
        #expect(IntentionPoint.points(of: Hubloo_V1_Task()).isEmpty)
    }

    @Test func aProofIsAnArtefactThePageKnows() {
        let artefacts: [Hubloo_V1_Artefact] = [.with { $0.id = "art_1" }, .with { $0.id = "art_2" }]
        func criterion(_ proof: String) -> Hubloo_V1_TaskCriterion { .with { $0.proofArtefactID = proof } }
        #expect(TaskPresentation.proof(of: criterion("art_2"), among: artefacts)?.id == "art_2")
        #expect(TaskPresentation.proof(of: criterion(""), among: artefacts) == nil, "a person ticked it")
        #expect(TaskPresentation.proof(of: criterion("gone"), among: artefacts) == nil)
    }

    @Test func thePullRequestsOfTheSubtasksAreThoseOfTheTask() {
        func made(_ number: Int32, _ task: Hubloo_V1_Task) -> Hubloo_V1_Task {
            var task = task
            task.pullRequests.append(
                .with {
                    $0.repository = "acme/api"
                    $0.number = number
                    $0.title = "PR \(number)"
                    $0.url = "https://github.com/acme/api/pull/\(number)"
                })
            return task
        }
        let tree = TaskTree([
            made(415, task("share")), made(416, made(415, task("dev", under: "share"))), task("alone"),
        ])
        let links = PullRequestLink.links(of: "share", in: tree)
        #expect(links.map(\.name) == ["api #415", "api #416"], "each once")
        #expect(links.first?.title == "PR 415")
        #expect(PullRequestLink.links(of: "alone", in: tree).isEmpty)
        #expect(PullRequestLink.links(of: "gone", in: tree).isEmpty)
    }
}

/// The commands on the execution, and what their buttons say meanwhile.
@MainActor @Suite struct ExecutionControlTests {
    private let transport = FakeTransport()

    private func store() async -> Store {
        transport.on(
            "GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse.with { $0.spaces = [.with { $0.id = "spc_1" }] })
        transport.on(
            "GET", "/v1/spaces/spc_1/tasks", answer: Hubloo_V1_ListTasksResponse.with { $0.tasks = [task("dev")] })
        transport.on("GET", "/v1/machine", answer: Hubloo_V1_GetMachineResponse.with { $0.machine.id = "mac" })
        let store = await Store.connected(machine: "mac", transport: transport, local: true)
        store.followTasks(of: "mac")
        await eventually("the tasks") { store.tasks.tree(of: "spc_1") != nil }
        return store
    }

    private func start(_ control: ExecutionControl, in store: Store) async {
        var settings = AppSettings()
        settings.sessions.model = "claude-opus-5-5"
        await control.start(
            "dev", mode: .agents, in: store,
            settings: ExecutionSettings(
                settings: settings,
                builder: SessionSettingsBuilder(secrets: InMemorySecretStore([.anthropicAPIKey: "sk-1"])),
                pins: NoPinnedKeys()))
    }

    @Test func startsWithTheSettingsOfTheUser() async throws {
        let store = await store()
        transport.on(
            "POST", "/v1/tasks/dev/execution",
            answer: Hubloo_V1_StartExecutionResponse.with { $0.task = running(.running, task("dev")) })
        let control = ExecutionControl()

        await start(control, in: store)

        #expect(control.failure == nil)
        #expect(!control.isSending)
        let request = try Hubloo_V1_StartExecutionRequest(serializedBytes: #require(transport.requests.last).body)
        #expect(request.mode == .agents)
        #expect(request.settings.model == "claude-opus-5-5")
        #expect(request.settings.env["ANTHROPIC_API_KEY"] == "sk-1", "in clear on the socket of a service without keys")
        #expect(store.tasks.tree(of: "spc_1")?.task("dev")?.execution.state == .running)
        await store.disconnect(machine: "mac")
    }

    @Test func saysACommandThatDidNotGoThrough() async {
        let store = await store()
        transport.on("POST", "/v1/tasks/dev/execution", failWith: "INTERNAL", status: 500)
        let control = ExecutionControl()

        await start(control, in: store)
        #expect(control.failure == "The execution could not start")
        await control.pause("dev", in: store)
        #expect(control.failure == "The execution could not be paused")
        await control.resume("dev", in: store)
        #expect(control.failure == "The execution could not resume")
        #expect(!control.isSending)
        await store.disconnect(machine: "mac")
    }

    @Test(arguments: [
        ("EXECUTION_RUNNING", "The execution is already running"),
        ("NOTHING_TO_EXECUTE", "No sub-task can start"),
        ("TASK_WITHOUT_FOLDER", "The task has no folder"),
    ])
    func saysWhyAnExecutionDidNotStart(code: String, message: String) async {
        let store = await store()
        transport.on("POST", "/v1/tasks/dev/execution", failWith: code, status: 409)
        let control = ExecutionControl()
        await start(control, in: store)
        #expect(control.failure == message)
        await store.disconnect(machine: "mac")
    }

    @Test func saysThatTheExecutionToPauseIsOver() async {
        let store = await store()
        transport.on("POST", "/v1/tasks/dev/execution/pause", failWith: "EXECUTION_NOT_RUNNING", status: 409)
        transport.on("POST", "/v1/tasks/dev/execution/resume", failWith: "EXECUTION_NOT_RUNNING", status: 409)
        let control = ExecutionControl()
        await control.pause("dev", in: store)
        #expect(control.failure == "The execution is over")
        control.failure = nil
        await control.resume("dev", in: store)
        #expect(control.failure == "The execution is over")
        await store.disconnect(machine: "mac")
    }
}
