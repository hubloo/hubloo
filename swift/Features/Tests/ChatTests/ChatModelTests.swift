import Composer
import DesignSystem
import FeatureCore
import Testing

@testable import Chat
@testable import Kit

@MainActor
final class RecordingHistory: HistoryCommands {
    private(set) var rewinds: [(itemID: String, scope: RewindScope)] = []
    private(set) var forks: [String] = []

    func rewind(_ sessionID: String, to itemID: String, scope: RewindScope) async throws {
        rewinds.append((itemID, scope))
    }

    func fork(_ sessionID: String, from itemID: String) async throws -> String {
        forks.append(itemID)
        return "ses_forked"
    }
}

@MainActor
final class NoCommands: SessionCommands {
    private(set) var titles: [String] = []

    func sendMessage(_ sessionID: String, text: String, now: Bool) async throws {}
    func interrupt(_ sessionID: String) async throws {}
    func answerPermission(_ sessionID: String, requestID: String, allow: Bool, always: Bool, message: String)
        async throws
    {}
    func answerQuestions(_ sessionID: String, requestID: String, answers: [Hubloo_V1_QuestionAnswer]) async throws {}
    func sendPlanBack(_ sessionID: String, requestID: String, feedback: String) async throws {}
    func updateSession(
        _ sessionID: String, title: String?, model: String?, effort: String?, permissionMode: String?
    ) async throws {
        if let title { titles.append(title) }
    }
}

@MainActor
@Suite struct ChatModelTests {
    private let history = RecordingHistory()
    private let commands = NoCommands()

    private func model(_ items: [Hubloo_V1_Item], copy: @escaping @MainActor (String) -> Void = { _ in }) -> ChatModel {
        let session = PreviewFixtures.session(ChatPreviewData.sessionID, "Auth", cwd: "/repo", state: .waiting)
        let store = Store(
            snapshot: StoreSnapshot(machines: ["m": .init(sessions: [session], items: [session.id: items])]))
        return ChatModel(
            sessionID: session.id, store: store, outbox: ComposerOutbox(), commands: commands, history: history,
            copy: copy)
    }

    private var conversation: [Hubloo_V1_Item] {
        var builder = ItemBuilder()
        builder.user("un")
        builder.text("réponse")
        builder.user("deux")
        builder.tool("Agent", input: #"{"subagent_type":"Explore"}"#)
        return builder.items
    }

    @Test func doubleEscapeChoosesAmongTheMessagesOfTheUserFromTheLast() async {
        let model = model(conversation)
        let start = ContinuousClock.now
        await model.composer.escape(at: start)
        await model.composer.escape(at: start + .milliseconds(100))
        #expect(model.rewind?.selected.text == "deux")
        model.moveRewind(by: -1)
        model.moveRewind(by: -1)
        #expect(model.rewind?.selected.text == "un")
        model.confirmRewind()
        await model.performRewind(.conversation)
        #expect(history.rewinds.map(\.itemID) == ["itm_1"])
        #expect(history.rewinds.map(\.scope) == [.conversation])
        #expect(model.rewind == nil)
    }

    @Test func theRewindFadesAllButTheMessagesOfTheUser() {
        let model = model(conversation)
        model.startRewind()
        let opacities = model.rows.map { TranscriptList.opacity(of: $0, during: model.rewind) }
        #expect(opacities == [Opacity.unchosen, Opacity.receded, 1, Opacity.receded, Opacity.receded])
        model.cancelRewind()
        #expect(model.rows.allSatisfy { TranscriptList.opacity(of: $0, during: model.rewind) == 1 })
    }

    @Test func theActionsOfABubbleCopyEditRewindAndFork() async {
        var copied: [String] = []
        let model = model(conversation) { copied.append($0) }
        var forked: [String] = []
        model.onFork = { forked.append($0) }
        let first = UserRow(id: "itm_1", itemID: "itm_1", text: "un")
        await model.perform(.copy, on: first)
        await model.perform(.edit, on: first)
        await model.perform(.fork, on: first)
        await model.perform(.rewind, on: first)
        #expect(copied == ["un"])
        #expect(model.composer.text == "un")
        #expect(history.forks == ["itm_1"])
        #expect(forked == ["ses_forked"])
        #expect(model.rewind?.selected.id == "itm_1")
        #expect(model.rewind?.isConfirming == true)
    }

    @Test func aSubAgentOpensInPlaceWithoutTheMessagesWaiting() {
        var items = conversation
        var builder = ItemBuilder()
        builder.text("trouvé")
        var sub = builder.items[0]
        sub.id = "itm_sub"
        sub.position = 99
        sub.agentID = "tu_4"
        items.append(sub)
        let model = model(items)
        model.composer.outbox.enqueue("plus tard", in: model.sessionID)
        model.openAgent("tu_4")
        #expect(model.openedAgent?.name == "Explore")
        #expect(model.rows.map(\.id) == ["itm_sub", "streaming"])
        model.closeAgent()
        #expect(model.rows.count == 6)
    }

    @Test func renamingSendsTheTitle() async {
        let model = model([])
        await model.rename("Nouveau")
        #expect(commands.titles == ["Nouveau"])
        #expect(model.title == "Auth")
    }

    @Test func aChatWithoutMessagesHasNoRewind() {
        let model = model([])
        model.startRewind()
        #expect(model.rewind == nil)
    }

    @Test func aDetailOpensAndClosesAtAnyTimeWhileItsCallRuns() {
        var builder = ItemBuilder()
        builder.tool("Bash", input: #"{"command":"sleep 30"}"#, status: .running)
        let model = model(builder.items)
        var toggles = 0
        model.willToggleDetail = { toggles += 1 }
        guard case .tools(_, let entries) = model.rows.first, let entry = entries.first else {
            Issue.record("no tool row")
            return
        }

        model.toggleDetail(entry.id)
        #expect(model.openDetails == [entry.id])
        var running = builder.items[0]
        running.toolCall.output = "une ligne"
        model.store.apply(running)
        #expect(model.rows.first != .tools(id: entry.id, entries: entries))
        #expect(model.openDetails == [entry.id])

        model.toggleDetail(entry.id)
        #expect(model.openDetails.isEmpty)
        #expect(toggles == 2)
    }
}
