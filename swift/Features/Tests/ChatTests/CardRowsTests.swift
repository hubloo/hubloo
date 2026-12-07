import AppKit
import Composer
import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The cards the agent shows in the conversation: their rows, what draws them, the hidden calls of
/// their tools, and the messages their buttons send. The commands of the chrome and the context of
/// a card are in `CardRowsTests+Commands.swift`, the helpers every element shares in
/// `CardRowsHelpersTests.swift`.
@MainActor
@Suite struct CardRowsTests {
    let commands = NoCommands()
    static let english = Locale(identifier: "en")

    /// A card of the reference element that asks, waiting for the user.
    static let approval = Hubloo_V1_Card.with {
        $0.cardID = "crd_1"
        $0.toolName = "request_approval"
        $0.title = "Push the branch?"
        $0.fallbackText = "Push feat/cards to origin."
        $0.state = .waiting
        $0.approval = .with { $0.action = "Push" }
    }

    /// A card that shows a migration, with a button that pauses it.
    static let migration = Hubloo_V1_Card.with {
        $0.cardID = "crd_2"
        $0.title = "PostgreSQL migration"
        $0.fallbackText = "Tables: 28%"
        $0.state = .shown
        $0.actions = [.with { $0.actionID = "pause" }, .with { $0.actionID = "drop" }]
        $0.actions[0].label = "Pause"
        $0.actions[1].label = "Drop the table"
        $0.actions[1].confirm = "Drop the table users?"
        $0.actions[1].style = .destructive
        $0.view = .init()
    }

    static func entry(_ card: Hubloo_V1_Card, id: String = "itm_1") -> CardEntry {
        CardEntry(id: id, sessionID: ChatPreviewData.sessionID, card: card)
    }

    func model(
        _ items: [Hubloo_V1_Item] = [], state: Hubloo_V1_SessionState = .waiting
    ) -> (ChatModel, Store) {
        let session = PreviewFixtures.session(ChatPreviewData.sessionID, "Cards", cwd: "/repo", state: state)
        let machine = StoreSnapshot.MachineSnapshot(
            sessions: [session], items: [session.id: items], itemScopes: [session.id: .main])
        let store = Store(snapshot: StoreSnapshot(machines: ["m": machine]), flushInterval: .zero)
        return (ChatModel(sessionID: session.id, store: store, commands: commands), store)
    }

    /// The conversation of a model, laid out in a view tall enough for every row.
    func controller(of model: ChatModel) -> TranscriptTableController {
        let controller = TranscriptTableController(model: model)
        controller.scrollView.frame = CGRect(x: 0, y: 0, width: 900, height: 900)
        controller.frameDidChange()
        controller.document.tile()
        return controller
    }

    func layout(_ row: TranscriptRow, state: RowState = RowState()) -> RowLayout {
        NativeRows.layout(row, state: state, in: .background(width: 500, readingSize: .medium, zoom: .actualSize))
    }

    func cardLayout(_ card: Hubloo_V1_Card, state: CardRowState = CardRowState()) -> RowLayout {
        CardRows.layout(Self.entry(card), state: state, context: CardContext(), width: 500, locale: Self.english)
    }

    func texts(_ layout: RowLayout) -> [String] {
        layout.texts.map(\.block.text.string)
    }

    func hit(_ command: String, in layout: RowLayout) -> RowHit? {
        layout.hits.first { $0.action == .command(command) }
    }

    private func call(_ name: String) -> Hubloo_V1_ToolCall {
        .with {
            $0.name = name
            $0.status = .succeeded
        }
    }

    @Test func aCardItemMakesOneCardRow() throws {
        var builder = ItemBuilder()
        builder.tool("Bash", input: #"{"command":"git status"}"#)
        builder.card(Self.approval)
        builder.tool("Bash", input: #"{"command":"git push"}"#)

        let rows = TranscriptBuilder().rows(for: builder.items)

        #expect(rows.map(\.id) == ["itm_1", "itm_2", "itm_3", "streaming"], "the card closes the group before it")
        guard case .card(let entry) = rows[1] else {
            Issue.record("the card is no card row: \(rows[1])")
            return
        }
        #expect(entry == CardEntry(id: "itm_2", sessionID: ChatPreviewData.sessionID, card: Self.approval))
    }

    @Test func everyToolOfHublooIsHidden() {
        #expect(ToolKinds.isHidden(call("mcp__hubloo__show_timeline")))
        #expect(ToolKinds.isHidden(call("mcp__hubloo__request_approval")))
        #expect(ToolKinds.isHidden(call("mcp__hubloo__set_title")))
        #expect(!ToolKinds.isHidden(call("mcp__other__x")))
        #expect(!ToolKinds.isHidden(call("show_timeline")), "a tool of another server keeps its name to itself")

        var builder = ItemBuilder()
        builder.tool("mcp__hubloo__show_timeline", input: "{}")
        builder.tool("mcp__other__x", input: "{}")
        let rows = TranscriptBuilder().rows(for: builder.items)
        guard case .tools(_, let entries) = rows.first else {
            Issue.record("no tool row: \(rows)")
            return
        }
        #expect(entries.flatMap(\.calls).map(\.name) == ["mcp__other__x"])
    }

    @Test func anUnknownBodyDrawsTheFallback() {
        var unknown = Self.approval
        unknown.body = nil
        var later = Self.approval
        later.componentVersion = CardRows.componentVersion + 1

        for card in [unknown, later] {
            let laid = cardLayout(card)

            #expect(texts(laid) == ["Push the branch?", "Push feat/cards to origin.", "Refuse…"])
            #expect(hit(CardCommand.declineWithReason, in: laid) != nil, "a card waiting on the user is declined")
        }
    }

    @Test func theFallbackKeepsTheButtonsAndTheStateOfItsCard() {
        var shown = Self.migration
        shown.body = nil
        let laid = cardLayout(shown)
        #expect(texts(laid) == ["PostgreSQL migration", "Tables: 28%", "Pause", "Drop the table"])
        #expect(hit(CardCommand.act("drop"), in: laid) != nil)
        #expect(
            hit(CardCommand.decline, in: laid) == nil && hit(CardCommand.declineWithReason, in: laid) == nil,
            "a card that asks nothing declines nothing")

        var declined = Self.approval
        declined.body = nil
        declined.state = .declined
        declined.answer.comment = "not now"
        let folded = cardLayout(declined)
        #expect(folded.height == ConversationLayouts.cardHeaderHeight, "a settled card folds into its line")
        #expect(texts(folded).contains { $0.contains("not now") }, "its line says why")
        let opened = cardLayout(declined, state: CardRowState(isOpen: true))
        #expect(texts(opened).contains("Push feat/cards to origin."))
        #expect(hit(CardCommand.declineWithReason, in: opened) == nil, "its question is settled")
    }

    @Test func theSymbolOfACardIsTheOneItNamesOrTheGenericOne() {
        #expect(CardRows.symbol(of: .with { $0.symbol = "clock" }) == .clock)
        #expect(CardRows.symbol(of: .with { $0.symbol = "no.such.symbol" }) == .card)
        #expect(CardRows.symbol(of: Hubloo_V1_Card()) == .card)
        #expect(CardRows.symbol(of: Hubloo_V1_Card(), default: .shield) == .shield, "an element may pick its own")
    }

    @Test func aCardActionMessageIsAGreyLineNotABubble() throws {
        var builder = ItemBuilder()
        builder.card(Self.migration)
        builder.cardAction(
            "The user clicked “Pause” on the card “PostgreSQL migration”.", cardID: "crd_2", actionID: "pause")

        let row = try #require(TranscriptBuilder().rows(for: builder.items).dropFirst().first)
        let laid = layout(row)

        #expect(texts(laid) == ["Pause · PostgreSQL migration"])
        #expect(!laid.items.contains { if case .bubble = $0 { true } else { false } })
        guard case .user(let user) = row else {
            Issue.record("the message is no message of the user: \(row)")
            return
        }
        #expect(user.shownText == "Pause · PostgreSQL migration", "VoiceOver and the rewind read the line")
    }

    @Test func anActionMessageWhoseCardIsNotLoadedNeverSaysTheSentenceOfTheAgent() throws {
        var builder = ItemBuilder()
        builder.cardAction("The user clicked “Pause” on the card “Old”.", cardID: "crd_9", actionID: "pause")

        let row = try #require(TranscriptBuilder().rows(for: builder.items).first)
        let laid = layout(row)

        #expect(texts(laid) == ["A button of a card"], "until the card comes among the rows")
        #expect(!laid.items.contains { if case .bubble = $0 { true } else { false } })
        guard case .user(let user) = row else {
            Issue.record("the message is no message of the user: \(row)")
            return
        }
        #expect(user.shownText == "A button of a card", "VoiceOver and the rewind read the line")
    }

    @Test func anActionMessageWhoseButtonIsGoneNamesItsCard() throws {
        // The agent showed the card again under its key, without the button.
        var replaced = Self.migration
        replaced.actions = []
        var builder = ItemBuilder()
        builder.card(replaced)
        builder.cardAction(
            "The user clicked “Pause” on the card “PostgreSQL migration”.", cardID: "crd_2", actionID: "pause")

        let row = try #require(TranscriptBuilder().rows(for: builder.items).dropFirst().first)

        #expect(texts(layout(row)) == ["A button of “PostgreSQL migration”"], "never the sentence of the agent")
    }

    @Test func aQueuedActionMessageNeverShowsItsText() throws {
        var builder = ItemBuilder()
        builder.card(Self.migration)
        builder.cardAction(
            "The user clicked “Pause” on the card “PostgreSQL migration”.", cardID: "crd_2", actionID: "pause",
            queued: true)
        let (model, _) = model(builder.items, state: .working)
        let controller = controller(of: model)

        let queued = try #require(model.composer.queuedMessages.first)
        #expect(queued.cardAction?.actionID == "pause")
        #expect(model.queuedLine(of: queued) == "Pause · PostgreSQL migration")
        let row = try #require(controller.rows.first { $0.id.hasPrefix("queued:") })
        #expect(row == .queued(queued))
        #expect(controller.accessibilityText(of: row) == "Pause · PostgreSQL migration")
        let typed = QueuedMessage(id: "itm_9", clientMessageID: "msg_9", text: "and the tests")
        #expect(model.queuedLine(of: typed) == nil, "a message the user typed shows its text")
        let elsewhere = QueuedMessage(
            id: "itm_9", clientMessageID: "msg_9", text: "The user clicked “Go”.",
            cardAction: .with {
                $0.cardID = "crd_9"
                $0.actionID = "go"
            })
        #expect(model.queuedLine(of: elsewhere) == "A button of a card")
    }

    @Test func theOpenStateOfACardSurvivesARelayout() async throws {
        var answered = Self.approval
        answered.state = .answered
        var builder = ItemBuilder()
        builder.user("Push it when you are done")
        builder.card(answered)
        let (model, store) = model(builder.items)
        let controller = controller(of: model)
        #expect(controller.infos["itm_2"]?.state.card.isOpen == false)
        let folded = try #require(controller.infos["itm_2"]?.height)

        controller.perform(.command(CardCommand.open), on: "itm_2")
        await eventually("the card opened in its row") { controller.infos["itm_2"]?.state.card.isOpen == true }
        #expect(model.cardState("itm_2").isOpen)
        #expect((controller.infos["itm_2"]?.height ?? 0) > folded, "the whole card shows")

        var changed = builder.items[1]
        changed.card.title = "Push the branch now?"
        store.apply(changed)
        controller.apply()
        let relaid = try #require(controller.infos["itm_2"])
        guard case .card(let entry) = relaid.row else {
            Issue.record("the row is no card: \(relaid.row)")
            return
        }
        #expect(entry.card.title == "Push the branch now?", "the card changed, its row is laid out again")
        #expect(relaid.state.card.isOpen, "and stays open")
        #expect(controller.layout(of: "itm_2").map(texts)?.contains("Push the branch now?") == true)
        controller.reset()
        controller.apply()
        #expect(controller.infos["itm_2"]?.state.card.isOpen == true, "the conversation shown again")
    }
}
