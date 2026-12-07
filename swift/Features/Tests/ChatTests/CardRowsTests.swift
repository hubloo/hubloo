import AppKit
import Composer
import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The cards the agent shows in the conversation: their rows, what draws them, the commands of the
/// chrome sent to the service, the hidden calls of their tools, and the messages their buttons send.
@MainActor
@Suite struct CardRowsTests {
    private let commands = NoCommands()

    /// A card of the reference element that asks, waiting for the user.
    private static let approval = Hubloo_V1_Card.with {
        $0.cardID = "crd_1"
        $0.toolName = "request_approval"
        $0.title = "Push the branch?"
        $0.fallbackText = "Push feat/cards to origin."
        $0.state = .waiting
        $0.approval = .with { $0.action = "Push" }
    }

    /// A card that shows a migration, with a button that pauses it.
    private static let migration = Hubloo_V1_Card.with {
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

    private static func entry(_ card: Hubloo_V1_Card, id: String = "itm_1") -> CardEntry {
        CardEntry(id: id, sessionID: ChatPreviewData.sessionID, card: card)
    }

    private func model(_ items: [Hubloo_V1_Item] = []) -> (ChatModel, Store) {
        let session = PreviewFixtures.session(ChatPreviewData.sessionID, "Cards", cwd: "/repo", state: .waiting)
        let machine = StoreSnapshot.MachineSnapshot(
            sessions: [session], items: [session.id: items], itemScopes: [session.id: .main])
        let store = Store(snapshot: StoreSnapshot(machines: ["m": machine]), flushInterval: .zero)
        return (ChatModel(sessionID: session.id, store: store, commands: commands), store)
    }

    private func layout(_ row: TranscriptRow, state: RowState = RowState()) -> RowLayout {
        NativeRows.layout(row, state: state, in: .background(width: 500, readingSize: .medium, zoom: .actualSize))
    }

    private func texts(_ layout: RowLayout) -> [String] {
        layout.texts.map(\.block.text.string)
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
            let laid = CardRows.layout(
                Self.entry(card), state: CardRowState(), width: 500, locale: Locale(identifier: "en"))
            let fallback = ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .card, title: card.title), text: card.fallbackText, width: 500)
            #expect(texts(laid) == ["Push the branch?", "Push feat/cards to origin."])
            #expect(laid.height == fallback.height)
        }
    }

    @Test func theSymbolOfACardIsTheOneItNamesOrTheGenericOne() {
        #expect(CardRows.symbol(of: .with { $0.symbol = "clock" }) == .clock)
        #expect(CardRows.symbol(of: .with { $0.symbol = "no.such.symbol" }) == .card)
        #expect(CardRows.symbol(of: Hubloo_V1_Card()) == .card)
        #expect(CardRows.symbol(of: Hubloo_V1_Card(), default: .shield) == .shield, "an element may pick its own")
    }

    @Test func answeringAnApprovalSendsTheApprovalAnswer() async {
        let (model, _) = model()

        await model.perform(card: CardCommand.answer, on: Self.entry(Self.approval))

        #expect(commands.cards == [.answer(cardID: "crd_1", answer: .with { $0.approval = .init() })])
    }

    @Test func declineSendsTheDecline() async {
        let (model, _) = model()

        await model.perform(card: CardCommand.decline, on: Self.entry(Self.approval))

        #expect(commands.cards == [.decline(cardID: "crd_1", comment: "")])
    }

    @Test func anActionSendsItsMessageOnceTheUserConfirmsIt() async throws {
        let (model, _) = model()
        let entry = Self.entry(Self.migration)

        await model.perform(card: CardCommand.act("pause"), on: entry)
        await model.perform(card: CardCommand.act("drop"), on: entry)

        #expect(commands.cards == [.act(cardID: "crd_2", actionID: "pause")], "a confirm waits for the user")
        let asked = try #require(model.pendingCardAction)
        let confirmation = Confirmation("Drop the table users?", action: "Drop the table", isDestructive: true)
        #expect(asked.confirmation == confirmation)
        await model.confirmCardAction(asked)
        #expect(commands.cards.last == .act(cardID: "crd_2", actionID: "drop"))
        #expect(model.pendingCardAction == nil)
    }

    @Test func aCommandTheChromeDoesNotKnowChangesNothing() async {
        let (model, _) = model()

        await model.perform(card: "card/header/0", on: Self.entry(Self.approval))
        await model.perform(card: CardCommand.act("unknown"), on: Self.entry(Self.migration))

        #expect(commands.cards.isEmpty)
        #expect(model.cardState("itm_1") == CardRowState())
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

    @Test func anActionMessageWhoseCardIsNotLoadedSaysItsText() throws {
        var builder = ItemBuilder()
        builder.cardAction("The user clicked “Pause” on the card “Old”.", cardID: "crd_9", actionID: "pause")

        let row = try #require(TranscriptBuilder().rows(for: builder.items).first)
        let laid = layout(row)

        #expect(texts(laid) == ["The user clicked “Pause” on the card “Old”."])
        #expect(!laid.items.contains { if case .bubble = $0 { true } else { false } })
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

    @Test func theOpenStateOfACardSurvivesARelayout() async throws {
        var answered = Self.approval
        answered.state = .answered
        var builder = ItemBuilder()
        builder.user("Push it when you are done")
        builder.card(answered)
        let (model, store) = model(builder.items)
        let controller = TranscriptTableController(model: model)
        controller.scrollView.frame = CGRect(x: 0, y: 0, width: 900, height: 900)
        controller.frameDidChange()
        controller.document.tile()
        #expect(controller.infos["itm_2"]?.state.card.isOpen == false)

        controller.perform(.command(CardCommand.open), on: "itm_2")
        await eventually("the card opened in its row") { controller.infos["itm_2"]?.state.card.isOpen == true }
        #expect(model.cardState("itm_2").isOpen)

        var changed = builder.items[1]
        changed.card.title = "Push the branch now?"
        store.apply(changed)
        controller.apply()
        #expect(controller.infos["itm_2"]?.state.card.isOpen == true, "the card changed, its row is laid out again")
        controller.reset()
        controller.apply()
        #expect(controller.infos["itm_2"]?.state.card.isOpen == true, "the conversation shown again")
    }
}
