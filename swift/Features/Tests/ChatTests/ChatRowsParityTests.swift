import Composer
import FeatureCore
import FeatureTesting
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The rows built again from the items that changed alone always equal the rows built whole,
/// whatever a long run of random edits does: items appended, updated anywhere, inserted between
/// others, pages put before, the list set whole, compactions, messages between agents, sub-agents
/// with their prompts, cards and the messages their buttons send, the chat moving between the
/// session and a sub-agent, and the work of the agent hidden and shown again.
@MainActor
@Suite struct ChatRowsParityTests {
    /// SplitMix64: the same edits for a seed, on every machine.
    struct Random: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }
    }

    /// The session under edit: its store, its chat, the agent shown and the positions to come.
    @MainActor
    final class Session {
        let store: Store
        let settings = SettingsModel(store: KeyValueSettingsStore(store: MemoryKeyValueStore()))
        let model: ChatModel
        var random: Random
        var agent = ""
        var next: Int64 = 100_000
        var oldest: Int64 = 100_000
        var count = 0

        init(seed: Int) {
            random = Random(state: UInt64(seed) &* 7919 &+ 1)
            let session = PreviewFixtures.session("ses_1", "Auth", cwd: "/repo", state: .working)
            store = Store(
                snapshot: StoreSnapshot(
                    machines: ["m": .init(sessions: [session], items: ["ses_1": []], itemScopes: ["ses_1": .main])]),
                flushInterval: .zero)
            model = ChatModel(sessionID: "ses_1", store: store, commands: NoCommands(), settings: settings)
        }

        var scope: ItemScope { agent.isEmpty ? .main : .agent(agent) }
        var list: ItemList { ItemList(sessionID: "ses_1", scope: scope) }
        var items: [Hubloo_V1_Item] { store.items(for: "ses_1", scope: scope) ?? [] }

        func pick(_ range: Range<Int>) -> Int { Int.random(in: range, using: &random) }

        /// A new item of a random kind at a position, of the agent shown unless told.
        func item(at position: Int64, kind: Int? = nil, agent: String? = nil) -> Hubloo_V1_Item {
            count += 1
            var item = Hubloo_V1_Item()
            item.id = "itm_\(count)"
            item.sessionID = "ses_1"
            item.position = position
            item.agentID = agent ?? self.agent
            switch kind ?? pick(0..<14) {
            case 0: item.userMessage = .with { $0.text = "m\(pick(0..<9))" }
            case 1: item.agentText = .with { $0.text = "t\(pick(0..<9))" }
            case 2: item.plan = .with { $0.text = "p" }
            case 3:
                item.notice = .with {
                    $0.kind = pick(0..<2) == 0 ? .compacted : .unspecified
                    $0.summary = "s"
                }
            case 4: item.turnEnded = .init()
            case 12: item.card = card(id: item.id)
            case 13:
                // The button of a card shown before, or of a card the list does not hold.
                item.userMessage = .with {
                    $0.text = "clicked"
                    $0.clientMessageID = "msg_\(item.id)"
                    $0.cardAction = .with {
                        $0.cardID = "crd_itm_\(pick(1..<count + 1))"
                        $0.actionID = pick(0..<3) == 0 ? "gone" : "go"
                    }
                }
            default: item.toolCall = call(id: item.id)
            }
            return item
        }

        /// A card shown, with a button, its id after its item.
        func card(id: String) -> Hubloo_V1_Card {
            .with {
                $0.cardID = "crd_\(id)"
                $0.title = "c\(pick(0..<9))"
                $0.state = pick(0..<2) == 0 ? .shown : .waiting
                $0.actions = [.with { $0.actionID = "go" }]
                $0.actions[0].label = "Go"
                $0.timeline = .init()
            }
        }

        /// A call of a random tool: a command, a read, an edit, a sub-agent, a message to one.
        func call(id: String) -> Hubloo_V1_ToolCall {
            let names = ["Bash", "Read", "Read", "Edit", "Task", "TodoWrite", "Grep", "SendMessage", "Agent"]
            let name = names[pick(0..<names.count)]
            let handle = ["a1", "a2", "scout"][pick(0..<3)]
            let statuses: [Hubloo_V1_ToolCallStatus] = [.running, .succeeded, .failed]
            return .with {
                $0.name = name
                $0.toolUseID = "toolu_\(id)"
                $0.status = statuses[pick(0..<3)]
                switch name {
                case "Edit": $0.inputJson = #"{"file_path":"/a.swift"}"#
                case "SendMessage": $0.inputJson = #"{"to":"\#(handle)","summary":"s","message":"m"}"#
                case "Agent", "Task":
                    // A sub-agent with a prompt, named by its nickname or by the id its result gives.
                    $0.inputJson = #"{"description":"d","prompt":"p \#(id)","name":"\#(handle)"}"#
                    $0.output = "done\nagentId: \(handle)x (internal)"
                default: $0.inputJson = #"{"command":"ls"}"#
                }
            }
        }

        /// The rows of the chat built whole, as the chat builds them.
        var whole: [TranscriptRow] {
            let prompt =
                model.openedAgent.map { $0.id == model.loadedAgent && !model.hasOlderItems ? $0.prompt : "" } ?? ""
            return TranscriptBuilder(
                agentID: agent, agentPrompt: prompt,
                agentDirectory: agent.isEmpty ? [:] : model.agentDirectory.directory(of: model.items(in: .main)),
                showsToolsAndEdits: settings.settings.appearance.showToolsAndEdits
            ).rows(for: items)
        }

        /// The last call of the session that started a sub-agent.
        var lastAgentCall: Hubloo_V1_Item? {
            (store.items(for: "ses_1", scope: .main) ?? []).last { item in
                if case .toolCall(let call) = item.content { ToolKinds.agents.contains(call.name) } else { false }
            }
        }
    }

    // MARK: - The edits

    private func append(_ session: Session) {
        session.store.apply(session.item(at: session.next))
        session.next += 1000
    }

    private func update(_ session: Session, nearEnd: Bool) {
        let items = session.items
        guard items.count > 3 else { return }
        var item = nearEnd ? items[items.count - session.pick(1..<4)] : items[session.pick(0..<items.count)]
        switch item.content {
        case .toolCall: item.toolCall.status = nearEnd ? .failed : .succeeded
        case .agentText: item.agentText.text += "!"
        // A card shown again under its key keeps its item and changes in place.
        case .card: item.card.title += "!"
        default: return
        }
        session.store.apply(item)
    }

    private func insertBetween(_ session: Session) {
        let items = session.items
        guard items.count > 2 else { return }
        let index = session.pick(1..<items.count)
        let between = (items[index - 1].position + items[index].position) / 2
        guard between != items[index - 1].position else { return }
        session.store.apply(session.item(at: between))
    }

    private func prependPage(_ session: Session) {
        var page: [Hubloo_V1_Item] = []
        for _ in 0..<session.pick(1..<15) {
            session.oldest -= 10
            page.insert(session.item(at: session.oldest), at: 0)
        }
        session.store.itemLists.prepend(page, in: session.list)
    }

    private func setWhole(_ session: Session) {
        var kept = session.items
        guard kept.count > 5 else { return }
        kept.removeLast(session.pick(1..<6))
        if session.pick(0..<2) == 0 { kept.remove(at: session.pick(0..<kept.count)) }
        session.store.itemLists[session.list] = kept
    }

    /// The items of the last sub-agent started, opening with a message that repeats its prompt.
    private func loadSubAgent(_ session: Session) {
        guard let call = session.lastAgentCall else { return }
        let agentID = call.toolCall.toolUseID
        let list = ItemList(sessionID: "ses_1", scope: .agent(agentID))
        guard session.store.itemLists[list] == nil else { return }
        var first = session.item(at: session.next, kind: 0, agent: agentID)
        first.userMessage.text = "p \(call.id)"
        var items = [first]
        for _ in 0..<5 {
            session.next += 1000
            items.append(session.item(at: session.next, agent: agentID))
        }
        session.next += 1000
        session.store.itemLists[list] = items
    }

    private func switchScope(_ session: Session) {
        if session.agent.isEmpty {
            guard let call = session.lastAgentCall,
                session.store.itemLists[ItemList(sessionID: "ses_1", scope: .agent(call.toolCall.toolUseID))] != nil
            else { return }
            session.model.openAgent(call.toolCall.toolUseID)
            session.agent = session.model.openedAgent?.id ?? ""
        } else {
            session.model.closeAgent()
            session.agent = ""
        }
    }

    private func edit(_ session: Session) {
        switch session.pick(0..<100) {
        case 0..<40: append(session)
        case 40..<55: update(session, nearEnd: false)
        case 55..<65: update(session, nearEnd: true)
        case 65..<75: insertBetween(session)
        case 75..<82: prependPage(session)
        case 82..<87: setWhole(session)
        case 87..<91:
            session.store.apply(session.item(at: session.next, kind: 3))
            session.next += 1000
        case 91..<95: loadSubAgent(session)
        case 95..<98: switchScope(session)
        default: try? session.settings.update { $0.appearance.showToolsAndEdits.toggle() }
        }
    }

    // MARK: - The tests

    /// The seeds run: a few in a debug build, whose slow rows hold the main actor from the other
    /// tests, all of them in release.
    nonisolated static let seeds: Range<Int> = {
        #if DEBUG
            0..<6
        #else
            0..<40
        #endif
    }()

    @Test(arguments: seeds) func randomEditsBuildTheRowsOfAWholeBuild(seed: Int) {
        let session = Session(seed: seed)
        for _ in 0..<60 { append(session) }
        #expect(Array(session.model.rows) == session.whole, "opened")
        for step in 0..<200 {
            edit(session)
            let rows = Array(session.model.rows)
            let whole = session.whole
            guard rows == whole else {
                let first = rows.indices.first { $0 >= whole.count || rows[$0] != whole[$0] } ?? rows.count
                Issue.record("seed \(seed) step \(step): row \(first) of \(rows.count) differs from \(whole.count)")
                return
            }
        }
    }

    /// An item inserted right before the last one that closes the groups, next to an open group,
    /// joins that group.
    @Test func anItemInsertedBeforeTheLastClosingItemJoinsTheGroupBeforeIt() {
        let session = Session(seed: 1)
        var tool = session.item(at: 100, kind: 9)
        tool.toolCall.name = "Bash"
        session.store.apply(tool)
        session.store.apply(session.item(at: 300, kind: 1))
        #expect(Array(session.model.rows) == session.whole)
        var late = session.item(at: 200, kind: 9)
        late.toolCall.name = "Bash"
        session.store.apply(late)
        #expect(Array(session.model.rows) == session.whole)
    }
}
