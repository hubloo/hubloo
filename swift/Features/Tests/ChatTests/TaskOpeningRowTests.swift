import AppKit
import Composer
import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import Chat

/// What the app says at the top of a chat of a task: the first row of its conversation, and no message.
@MainActor
@Suite struct TaskOpeningRowTests {
    private let transport = FakeTransport()

    /// The chat of a session of role, on a task the app knows unless knowsTask is false, whose
    /// conversation holds a message and its answer.
    private func model(
        _ role: Hubloo_V1_TaskRole = .chat, title: String = "Cut it in two", knowsTask: Bool = true,
        hasMore: Bool = false, start: Hubloo_V1_TaskStart = .unspecified
    ) async -> ChatModel {
        var session = PreviewFixtures.session(ChatPreviewData.sessionID, title, cwd: "/work/api", state: .waiting)
        session.taskID = role == .unspecified ? "" : "share"
        session.taskRole = role
        session.taskStart = start
        var builder = ItemBuilder()
        builder.user("Cut it in two")
        builder.text("Done.")
        transport.on(
            "GET", "/v1/sessions/\(session.id)/items",
            answer: Hubloo_V1_ListItemsResponse.with {
                $0.items = builder.items
                $0.hasMore_p = hasMore
            })
        transport.on(
            "GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse.with { $0.spaces = [.with { $0.id = "spc_1" }] })
        transport.on(
            "GET", "/v1/spaces/spc_1/tasks",
            answer: Hubloo_V1_ListTasksResponse.with { $0.tasks = knowsTask ? [Self.task("Share a ride")] : [] })
        transport.on("PATCH", "/v1/tasks/share") { _ in
            Hubloo_V1_UpdateTaskResponse.with { $0.task = Self.task("Share a trip") }
        }
        let store = await Store.connected(
            machine: PreviewFixtures.machineID, transport: transport, sessions: [session])
        store.followTasks(of: PreviewFixtures.machineID)
        await eventually("the tasks") { store.tasks.tree(of: "spc_1") != nil }
        return ChatModel(sessionID: session.id, store: store, commands: NoCommands())
    }

    private nonisolated static func task(_ title: String) -> Hubloo_V1_Task {
        .with {
            $0.id = "share"
            $0.spaceID = "spc_1"
            $0.title = title
            $0.folders = [.with { $0.name = "api" }]
        }
    }

    private func controller(_ model: ChatModel) -> TranscriptTableController {
        let controller = TranscriptTableController(model: model)
        controller.scrollView.frame = CGRect(x: 0, y: 0, width: 900, height: 900)
        controller.frameDidChange()
        controller.document.tile()
        return controller
    }

    @Test func theChatOpensOnItsTaskOnceItsBeginningIsLoaded() async {
        let model = await model()
        #expect(model.rows.map(\.id) == ["streaming"], "nothing says yet whether older messages remain")
        await model.load()
        #expect(model.rows.map(\.id) == ["opening", "itm_1", "itm_2", "streaming"])
        #expect(model.rows.first == .opening(TaskOpening(title: "Share a ride", folders: ["api"])))
    }

    @Test func itNeverStandsAboveOlderMessages() async {
        let model = await model(hasMore: true)
        await model.load()
        #expect(model.rows.map(\.id) == ["itm_1", "itm_2", "streaming"])
        transport.on("GET", "/v1/sessions/\(model.sessionID)/items", answer: Hubloo_V1_ListItemsResponse())
        await model.loadOlder()
        #expect(model.rows.first?.id == "opening")
    }

    @Test(arguments: [Hubloo_V1_TaskRole.unspecified, .panel, .orchestrator, .worker, .reviewer])
    func noOtherSessionHasOne(role: Hubloo_V1_TaskRole) async {
        let model = await model(role)
        await model.load()
        #expect(model.rows.map(\.id) == ["itm_1", "itm_2", "streaming"])
    }

    @Test func aTaskTheAppDoesNotKnowOpensNothing() async {
        let model = await model(title: "", knowsTask: false)
        await model.load()
        #expect(model.rows.first?.id == "itm_1")
        #expect(model.title == SessionPresentation.untitled)
    }

    @Test func itFollowsTheTaskAndLeavesTheOtherRows() async throws {
        let model = await model()
        await model.load()
        let controller = controller(model)
        let other = controller.infos["itm_1"]?.version
        try await model.store.tasks.updateTask("share") { $0.title = "Share a trip" }
        controller.apply()
        #expect(controller.rows.map(\.id) == ["opening", "itm_1", "itm_2", "streaming"])
        #expect(controller.accessibilityText(of: controller.rows[0])?.contains("Share a trip") == true)
        #expect(controller.infos["opening"]?.row == controller.rows[0], "laid out again")
        #expect(controller.infos["itm_1"]?.version == other)
    }

    @Test func itIsLaidOutAsATextOfTheAgentAndIsNoMessage() async throws {
        let model = await model()
        await model.load()
        let controller = controller(model)
        let laid = try #require(controller.layout(of: "opening"))
        let words = String(TaskOpening(title: "Share a ride", folders: ["api"]).text().characters)
        #expect(laid.texts.map(\.block.text.string) == [words])
        let twin = NativeRows.layout(
            .agentText(id: "twin", text: "We are on the task.  \nWhat do you want to do?", followsLive: false),
            state: RowState(), in: .background(width: controller.width, readingSize: .medium, zoom: .actualSize))
        #expect(laid.height == twin.height)
        #expect(laid.texts.first?.origin == twin.texts.first?.origin)

        #expect(controller.accessibilityText(of: 0) == words, "VoiceOver reads it")
        #expect(laid.hits.isEmpty)
        controller.selectAllText()
        #expect(controller.selectedText == "Cut it in two\n\nDone.", "a copy takes the messages alone")
        #expect(model.rewindCandidates.map(\.id) == ["itm_1"])
        #expect(!TranscriptRow.opening(TaskOpening(title: "Share a ride")).isItem)
    }

    /// The chat of a session whose agent the service started on the brief of the task, holding items.
    private func brief(_ items: [Hubloo_V1_Item]) async -> ChatModel {
        let model = await model(title: "", start: .intention)
        transport.on(
            "GET", "/v1/sessions/\(model.sessionID)/items",
            answer: Hubloo_V1_ListItemsResponse.with { $0.items = items })
        return model
    }

    /// A conversation the service opens, with one more message of its own in the queue; both marked as
    /// older services did when marked.
    private func opened(marked: Bool = false) -> [Hubloo_V1_Item] {
        var builder = ItemBuilder()
        builder.received("Write the brief of the task **Share a ride**.", from: "Hubloo")
        builder.text("The app holds no map yet. What do you have in mind?")
        builder.user("A shared one")
        builder.received("Go on.", from: "Hubloo", queued: true)
        return builder.items.map { item in
            var item = item
            if marked, item.userMessage.hasSender { item.userMessage.hidden = true }
            return item
        }
    }

    @Test(arguments: [false, true])
    func aChatItsAgentStartsOpensOnTheMessageOfTheService(marked: Bool) async throws {
        let model = await brief(opened(marked: marked))
        await model.load()

        #expect(model.rows.map(\.id) == ["itm_1", "itm_2", "itm_3", "streaming", "queued:itm_4"])
        #expect(model.title == "Share a ride")
        #expect(model.rewindCandidates.map(\.id) == ["itm_3"])
        let controller = controller(model)
        #expect(controller.accessibilityText(of: 0)?.hasPrefix("Sent by Hubloo\nWrite the brief of the task") == true)
        let worker = await self.model(.worker)
        transport.on(
            "GET", "/v1/sessions/\(worker.sessionID)/items",
            answer: Hubloo_V1_ListItemsResponse.with { $0.items = opened() })
        await worker.load()
        #expect(Array(worker.rows) == Array(model.rows), "as the first message of a session of an execution")
    }

    @Test func aChatItsAgentStartsHoldsNothingBeforeThatMessage() async throws {
        let model = await brief([])
        try await model.store.loadItems(for: model.sessionID, scope: .main)

        let opened = ChatModel(sessionID: model.sessionID, store: model.store, commands: NoCommands())

        #expect(opened.rows.map(\.id) == ["streaming"])
        #expect(opened.title == "Share a ride")
    }

    @Test func theChatHasTheNameOfTheTaskUntilItsAgentNamesIt() async {
        #expect(await model(title: "").title == "Share a ride")
        #expect(await model(title: "Cut it in two").title == "Cut it in two")
        #expect(await model(.worker, title: "").title == SessionPresentation.untitled)
    }
}
