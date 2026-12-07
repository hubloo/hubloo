import Composer
import DesignSystem
import FeatureCore
import FeatureTesting
import Observation
import Testing

@testable import Chat
@testable import Kit

/// Changes records whether an observation saw a change.
final class Changes: @unchecked Sendable {
    var happened = false
}

@MainActor
final class RecordingHistory: HistoryCommands {
    private(set) var rewinds: [(itemID: String, scope: RewindScope)] = []
    private(set) var forks: [String] = []
    var fails = false
    var forkFails = false
    /// The texts of the queued messages each rewind drops.
    var dropped: [String] = []

    func rewind(_ sessionID: String, to itemID: String, scope: RewindScope) async throws -> [String] {
        if fails { throw HistoryUnavailable() }
        rewinds.append((itemID, scope))
        return dropped
    }

    func fork(_ sessionID: String, from itemID: String) async throws -> String {
        if forkFails { throw HistoryUnavailable() }
        forks.append(itemID)
        return "ses_forked"
    }
}

@MainActor
final class NoCommands: SessionCommands {
    /// CardSent is a command sent to a card.
    enum CardSent: Equatable {
        case answer(cardID: String, answer: Hubloo_V1_CardAnswer)
        case decline(cardID: String, comment: String)
        case act(cardID: String, actionID: String)
    }

    private(set) var titles: [String] = []
    private(set) var interrupts = 0
    /// The commands sent to the cards, in order.
    private(set) var cards: [CardSent] = []

    func sendMessage(_ sessionID: String, text: String, images: [MessageImage], now: Bool) async throws {}
    func withdrawMessage(_ sessionID: String, clientMessageID: String) async throws -> Bool { true }
    func takeImagesSent(_ sessionID: String, clientMessageID: String) -> [MessageImage] { [] }
    func sendNow(_ sessionID: String, clientMessageID: String) async throws -> Bool { true }
    func interrupt(_ sessionID: String, queued: [String]) async throws { interrupts += 1 }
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
    func reconnectNow(machine machineID: String) async {}
    func answerCard(sessionID: String, cardID: String, answer: Hubloo_V1_CardAnswer) async throws {
        try await sent(.answer(cardID: cardID, answer: answer))
    }
    func declineCard(sessionID: String, cardID: String, comment: String) async throws {
        try await sent(.decline(cardID: cardID, comment: comment))
    }
    func actOnCard(sessionID: String, cardID: String, actionID: String) async throws {
        try await sent(.act(cardID: cardID, actionID: actionID))
    }

    /// What the service answers the commands to the cards with: nil for a success.
    var cardFailure: (any Error)?
    /// While true, the next command to a card is recorded, then waits for `releaseCards()` to return;
    /// those after it return at once.
    var holdsNextCard = false
    private var held: CheckedContinuation<Void, Never>?

    /// Lets the command to a card held return.
    func releaseCards() {
        held?.resume()
        held = nil
    }

    private func sent(_ command: CardSent) async throws {
        cards.append(command)
        if holdsNextCard {
            holdsNextCard = false
            await withCheckedContinuation { held = $0 }
        }
        if let cardFailure { throw cardFailure }
    }
}

@MainActor
@Suite struct ChatModelTests {
    private let history = RecordingHistory()
    private let commands = NoCommands()

    private func model(
        _ items: [Hubloo_V1_Item], state: Hubloo_V1_SessionState = .waiting,
        copy: @escaping @MainActor (String) -> Void = { _ in }
    ) -> ChatModel {
        let session = PreviewFixtures.session(ChatPreviewData.sessionID, "Auth", cwd: "/repo", state: state)
        let store = Store(
            snapshot: StoreSnapshot(machines: ["m": .init(sessions: [session], items: [session.id: items])]))
        return ChatModel(
            sessionID: session.id, store: store, commands: commands, history: history,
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
        #expect(history.rewinds.map(\.itemID) == ["itm_1"], "editing goes back to just before the message")
        #expect(history.rewinds.map(\.scope) == [.conversation])
        #expect(history.forks == ["itm_1"])
        #expect(forked == ["ses_forked"])
        #expect(model.rewind?.selected.id == "itm_1")
        #expect(model.rewind?.isConfirming == true)
    }

    @Test func editingAMessageBringsBackAfterItTheQueuedMessagesTheRewindDropped() async {
        history.dropped = ["plus tard", "  et ensuite \n"]
        let model = model(conversation)
        await model.perform(.edit, on: UserRow(id: "itm_3", itemID: "itm_3", text: "deux"))
        #expect(model.composer.text == "deux\n\nplus tard\n\net ensuite")
    }

    @Test func aRewindBringsTheQueuedMessagesItDroppedBackToTheComposer() async {
        history.dropped = ["plus tard"]
        let model = model(conversation)
        model.composer.text = "en cours"
        await model.perform(.rewind, on: UserRow(id: "itm_1", itemID: "itm_1", text: "un"))
        await model.performRewind(.conversationAndCode)
        #expect(model.composer.text == "en cours\n\nplus tard", "what the user was writing stays first")
        #expect(model.composer.queuedMessages.isEmpty, "nothing goes to the agent without the user")
    }

    @Test func aRewindThatDropsNothingLeavesTheComposerAsItIs() async {
        let model = model(conversation)
        model.composer.text = "en cours "
        await model.perform(.rewind, on: UserRow(id: "itm_1", itemID: "itm_1", text: "un"))
        await model.performRewind(.conversation)
        #expect(model.composer.text == "en cours ")
    }

    @Test func aMessageWhoseRewindFailsStaysOutOfTheComposer() async {
        history.fails = true
        let model = model(conversation)
        await model.perform(.edit, on: UserRow(id: "itm_1", itemID: "itm_1", text: "un"))
        #expect(model.composer.text.isEmpty)
        #expect(model.failure == ChatModel.editRefused)
        model.dismissFailure()
        #expect(model.failure == nil)
        await model.perform(.edit, on: UserRow(id: "msg_p", itemID: nil, text: "en attente"))
        #expect(model.composer.text == "en attente", "a pending message has nothing to rewind")
    }

    @Test func anImportedMessageCanOnlyBeCopied() async {
        var builder = ItemBuilder()
        builder.user("importé", imported: true)
        builder.text("réponse")
        builder.user("relancé")
        let model = model(builder.items)
        let users = model.rows.compactMap { row -> UserRow? in
            if case .user(let user) = row { return user }
            return nil
        }
        #expect(users.map(\.actions) == [[.copy], UserMessageAction.allCases])

        for action in [UserMessageAction.edit, .rewind, .fork] {
            await model.perform(action, on: users[0])
        }
        #expect(history.rewinds.isEmpty)
        #expect(history.forks.isEmpty)
        #expect(model.rewind == nil)
        #expect(model.composer.text.isEmpty)
        model.startRewind()
        #expect(model.rewind?.candidates.map(\.text) == ["relancé"])
    }

    @Test func aRefusedForkOrRewindIsShown() async {
        history.fails = true
        history.forkFails = true
        let model = model(conversation)
        let first = UserRow(id: "itm_1", itemID: "itm_1", text: "un")
        await model.perform(.fork, on: first)
        #expect(model.failure == ChatModel.forkRefused)
        await model.perform(.rewind, on: first)
        await model.performRewind(.code)
        #expect(model.failure == ChatModel.rewindRefused)
    }

    @Test func theStoreNamesTheMessagesOfTheHistoryCommandsByTheirIdentifier() async throws {
        let transport = FakeTransport()
        var message = Hubloo_V1_Item()
        message.id = "itm_1"
        message.sessionID = "ses_1"
        message.userMessage.clientMessageID = "msg_1"
        var imported = message
        imported.id = "itm_2"
        imported.userMessage.clientMessageID = ""
        transport.on(
            "POST", "/v1/sessions/ses_1/rewind",
            answer: Hubloo_V1_RewindSessionResponse.with { $0.dropped = [.with { $0.text = "plus tard" }] })
        transport.on(
            "POST", "/v1/sessions/ses_1/fork",
            answer: Hubloo_V1_ForkSessionResponse.with { $0.session.id = "ses_2" })
        transport.on(
            "GET", "/v1/sessions/ses_1/items",
            answer: Hubloo_V1_ListItemsResponse.with { $0.items = [message, imported] })
        let session = PreviewFixtures.session("ses_1", "Auth", cwd: "/repo", state: .waiting)
        let store = await Store.connected(machine: "m", transport: transport, sessions: [session])
        try await store.loadItems(for: "ses_1")

        let dropped = try await store.rewind("ses_1", to: "itm_1", scope: .code)
        let forked = try await store.fork("ses_1", from: "itm_1")

        #expect(forked == "ses_2")
        #expect(dropped == ["plus tard"])
        let rewind = try Hubloo_V1_RewindSessionRequest(
            serializedBytes: try #require(transport.requests.dropFirst().first).body)
        #expect(rewind.clientMessageID == "msg_1")
        #expect(rewind.mode == .code)
        await #expect(throws: HistoryUnavailable()) { try await store.rewind("ses_1", to: "itm_2", scope: .code) }
        await #expect(throws: HistoryUnavailable()) { _ = try await store.fork("ses_1", from: "itm_9") }
        await store.disconnect(machine: "m")
    }

    @Test func aRewindNeverBringsTheSentenceOfAButtonOfACardToTheComposer() async throws {
        let transport = FakeTransport()
        var message = Hubloo_V1_Item()
        message.id = "itm_1"
        message.sessionID = "ses_1"
        message.userMessage.clientMessageID = "msg_1"
        let clicked = Hubloo_V1_UserMessage.with {
            $0.text = "The user clicked “Pause” on the card “PostgreSQL migration”."
            $0.cardAction = .with {
                $0.cardID = "crd_2"
                $0.actionID = "pause"
            }
        }
        transport.on(
            "POST", "/v1/sessions/ses_1/rewind",
            answer: Hubloo_V1_RewindSessionResponse.with {
                $0.dropped = [.with { $0.text = "plus tard" }, clicked, .with { $0.text = "et ensuite" }]
            })
        transport.on(
            "GET", "/v1/sessions/ses_1/items",
            answer: Hubloo_V1_ListItemsResponse.with { $0.items = [message] })
        let session = PreviewFixtures.session("ses_1", "Auth", cwd: "/repo", state: .waiting)
        let store = await Store.connected(machine: "m", transport: transport, sessions: [session])
        try await store.loadItems(for: "ses_1")
        let model = ChatModel(sessionID: "ses_1", store: store, commands: commands)

        await model.perform(.edit, on: UserRow(id: "itm_1", itemID: "itm_1", text: "un"))

        #expect(model.composer.text == "un\n\nplus tard\n\net ensuite", "the messages the user typed come back, alone")
        #expect(!model.composer.text.contains("clicked"))
        await store.disconnect(machine: "m")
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
        var waiting = ItemBuilder()
        waiting.user("plus tard", queued: true)
        var queued = waiting.items[0]
        queued.id = "itm_queued"
        queued.position = 100
        items.append(queued)
        let model = model(items)
        model.openAgent("tu_4")
        #expect(model.openedAgent?.name == "Explore")
        #expect(model.rows.map(\.id) == ["itm_sub", "streaming"])
        model.closeAgent()
        #expect(model.rows.count == 6)
    }

    @Test func aSubAgentChatOpensOnThePromptOfItsCallOnceItsFirstPageCame() async {
        var builder = ItemBuilder()
        builder.user("go")
        builder.tool("Agent", input: #"{"description":"audit","prompt":"Audit the routes.","subagent_type":"Explore"}"#)
        builder.text("found")
        var items = builder.items
        items[2].agentID = "tu_2"
        let model = model(items)
        model.openAgent("tu_2")
        #expect(model.openedAgent?.prompt == "Audit the routes.")
        // Not before its first page came, which says whether older items remain above.
        #expect(model.rows.map(\.id) == ["itm_3", "streaming"])
        await eventually("the prompt of the sub-agent") { model.rows.count >= 3 }
        #expect(model.rows.map(\.id) == ["prompt:tu_2", "itm_3", "streaming"])
        model.closeAgent()
        #expect(!model.rows.contains { $0.id.hasPrefix("prompt:") })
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
        model.didToggleDetail = { _ in toggles += 1 }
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

    @Test func openingADetailRedrawsItsRowAlone() {
        let model = model([])
        let changed = Changes()
        withObservationTracking {
            _ = model.isDetailOpen("b")
        } onChange: {
            changed.happened = true
        }
        model.toggleDetail("a")
        #expect(!changed.happened)
        #expect(model.isDetailOpen("a"))
        model.toggleDetail("b")
        #expect(changed.happened)
    }
}

/// Editing a message of images.
extension ChatModelTests {
    @Test func editingAMessageBringsBackThePreviewsOfItsImages() async {
        let model = model(conversation)
        let preview = TranscriptImageTests.preview(width: 384, height: 216)
        let row = UserRow(
            id: "itm_3", itemID: "itm_3", text: "deux", images: [TranscriptImage(key: "itm_3/0", data: preview)])

        await model.perform(.edit, on: row)
        await model.composer.attachments.prepared()

        #expect(model.composer.text == "deux")
        #expect(model.composer.images.map(\.image.data) == [preview], "a preview is sent as it is")
        #expect(model.composer.images.map(\.image.width) == [384])
        #expect(model.composer.images.map(\.isPreview) == [true], "its chip says it goes at reduced size")
    }
}
