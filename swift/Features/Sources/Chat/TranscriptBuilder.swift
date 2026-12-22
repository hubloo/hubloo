import Composer
import DesignSystem
import FeatureCore
import Foundation
import Kit

/// TranscriptBuilder turns the items of a session into the rows of its chat. It is pure: the same
/// items always give the same rows, with stable ids, so the list only redraws the rows that change.
/// The rows hold no live text: the last text of the conversation and the streaming row read it in
/// their own views, so the text being written redraws them alone.
public struct TranscriptBuilder: Sendable {
    /// The agent whose conversation is shown: empty for the agent of the session, the id of the
    /// call that started a sub-agent for its own chat.
    public var agentID = ""
    /// The messages of the user the service has not reflected yet, as rows without item.
    public var pending: [UserRow] = []
    /// The messages of the user waiting in the queue of the agent, which their items leave out of
    /// the conversation: they show after it.
    public var queued: [QueuedMessage] = []
    /// The prompt the agent of the session sent the sub-agent whose chat is shown, which opens it;
    /// empty for none, or while the first items of the sub-agent are still to load.
    public var agentPrompt = ""
    /// What the app says at the top of the chat of a session about its task, nil for nothing, or while
    /// older items are still to load.
    public var opening: TaskOpening?
    /// What the messages to the sub-agents started out of the rows call them, by their handles:
    /// for the chat of a sub-agent, those the agent of the session started.
    public var agentDirectory: [String: String] = [:]
    /// showsToolsAndEdits tells whether the rows show the work of the agent: its tools, the files it
    /// changes, its sub-agents and its messages to them. Without it, the conversation alone stays.
    public var showsToolsAndEdits = true

    public init(
        agentID: String = "", pending: [UserRow] = [],
        queued: [QueuedMessage] = [], agentPrompt: String = "", opening: TaskOpening? = nil,
        agentDirectory: [String: String] = [:], showsToolsAndEdits: Bool = true
    ) {
        self.agentID = agentID
        self.pending = pending
        self.queued = queued
        self.agentPrompt = agentPrompt
        self.opening = opening
        self.agentDirectory = agentDirectory
        self.showsToolsAndEdits = showsToolsAndEdits
    }

    /// The rows of the given items, in their order, the last text among them following its live
    /// text; then the streaming row of the text of items not received yet, the pending messages and
    /// the queued ones.
    public func rows(for items: [Hubloo_V1_Item]) -> [TranscriptRow] {
        finish(assemble(items[...]))
    }

    /// The rows of the given items alone, in their order, as they stand before the live text and
    /// the messages not received yet are added. A message waiting in the queue of the agent is no
    /// row of the conversation yet. cards are those the rows before the items showed, by their ids:
    /// a message sent by one of their buttons is named as it is assembled.
    func assemble(_ items: ArraySlice<Hubloo_V1_Item>, cards: [String: Hubloo_V1_Card] = [:]) -> AssembledRows {
        var assembly = Assembly(known: agentDirectory, cards: cards)
        for item in items where item.agentID == agentID && !QueuedMessage.isWaiting(item) {
            add(item, to: &assembly)
        }
        assembly.closeGroups()
        return assembly.assembled
    }

    /// Where the rows assembled stand among the rows finished: a row assembled at index i stands at
    /// i + offset, after the row the chat opens on: a sub-agent whose first message repeats its prompt
    /// drops that message.
    func offset(of assembled: AssembledRows) -> Int {
        guard lead != nil else { return 0 }
        return dropsFirst(of: assembled) ? 0 : 1
    }

    /// The row the chat opens on, out of its items: the prompt of a sub-agent, or what the app says of
    /// the task of the session; nil for neither.
    private var lead: TranscriptRow? {
        if hasPrompt { return .agentPrompt(id: "prompt:\(agentID)", text: agentPrompt) }
        return agentID.isEmpty ? opening.map(TranscriptRow.opening) : nil
    }

    /// Whether the chat opens on the prompt of a sub-agent.
    private var hasPrompt: Bool { !agentID.isEmpty && !agentPrompt.isEmpty }

    /// Whether the first row assembled is the prompt again: the service keeps the prompt of a
    /// sub-agent in the call that started it, not among the items of the sub-agent, and one that
    /// came as its first message shows once, as the prompt.
    private func dropsFirst(of assembled: AssembledRows) -> Bool {
        guard hasPrompt, case .user(let user) = assembled.rows.first else { return false }
        return user.text.trimmingCharacters(in: .whitespacesAndNewlines)
            == agentPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The rows assembled, finished whole.
    func finish(_ assembled: AssembledRows) -> [TranscriptRow] {
        var rows = RowList()
        finish(assembled, into: &rows)
        return Array(rows)
    }

    /// Finishes the rows assembled into rows, which holds the first rows finished already, kept from
    /// a build before: puts the others after them, the one the chat opens on first, their messages
    /// naming the sub-agents they go to, the last text among them following its live text, then the
    /// streaming row, the pending messages and the queued ones. The rows kept hold neither the last
    /// text nor a message still unnamed.
    func finish(_ assembled: AssembledRows, into rows: inout RowList) {
        let start = rows.count
        if start == 0, let lead { rows.append(lead) }
        let first = min(max(start - offset(of: assembled), dropsFirst(of: assembled) ? 1 : 0), assembled.rows.count)
        // The rows that change on the way, the others taken by runs: a lookup per message left
        // unnamed, never one per row.
        var changed: [Int: TranscriptRow] = [:]
        for index in assembled.unresolved where index >= first {
            changed[index] = assembled.resolved(assembled.rows[index], known: agentDirectory)
        }
        if let live = assembled.rows.lastIndex(where: \.isText), live >= first {
            changed[live] = (changed[live] ?? assembled.rows[live]).followingLive()
        }
        var next = first
        for (index, row) in changed.sorted(by: { $0.key < $1.key }) {
            rows.append(contentsOf: assembled.rows[next..<index])
            rows.append(row)
            next = index + 1
        }
        rows.append(contentsOf: assembled.rows[next...])
        rows.append(.streaming)
        for user in pending { rows.append(.user(user)) }
        for message in queued {
            rows.append(
                message.sender.map {
                    .received(ReceivedMessage(id: message.id, text: message.text, sender: $0, isQueued: true))
                } ?? .queued(message))
        }
    }

    /// The index of the first message of the user among the items, and that of its row: the rows
    /// from it on stay as they are when older items come before it.
    func firstMessage(of items: [Hubloo_V1_Item], assembled: AssembledRows) -> (item: Int, row: Int)? {
        guard
            let item = items.firstIndex(where: {
                $0.agentID == agentID && isTakenMessage($0) && !$0.userMessage.hidden
            }),
            let row = assembled.rows.firstIndex(where: { $0.id == items[item].id })
        else { return nil }
        return (item, row)
    }

    /// The rows of the items before the last one that closes the groups among them, which items
    /// coming after never change: a row of its own (a message, a text, a file, a plan, a notice, a
    /// message to an agent, a card) closes the group of tools or agents before it. It stands before the
    /// first message waiting in the queue of the agent, whose item leaves the queue for a new one
    /// once the agent takes it: what comes after the message is assembled again, not all the
    /// conversation. Nil when none stands among them.
    func prefix(of items: [Hubloo_V1_Item], assembled: AssembledRows) -> TranscriptPrefix? {
        let end = queued.first.map { Self.index(of: $0.position, in: items) } ?? items.endIndex
        guard let item = items[..<end].lastIndex(where: { $0.agentID == agentID && closesGroups($0) }),
            let row = assembled.rows.lastIndex(where: { $0.id == items[item].id })
        else { return nil }
        return TranscriptPrefix(itemCount: item, rowCount: row)
    }

    /// The index of the first of items, which stand by position, at position or after it.
    static func index(of position: Int64, in items: [Hubloo_V1_Item]) -> Int {
        var low = 0
        var high = items.count
        while low < high {
            let middle = (low + high) / 2
            if items[middle].position < position { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// The index of the last message of the user the agent took among the items: the text streams
    /// into the items after it alone.
    func turnStart(of items: [Hubloo_V1_Item]) -> Int? {
        items.lastIndex { $0.agentID == agentID && isTakenMessage($0) }
    }

    /// Whether an item is a message given to the agent, out of its queue: one that is hidden too, which
    /// starts a turn as any other.
    private func isTakenMessage(_ item: Hubloo_V1_Item) -> Bool {
        item.content.isUserMessage && !QueuedMessage.isWaiting(item)
    }

    /// Whether an item takes a row of its own, which closes the group of tools or agents before it.
    private func closesGroups(_ item: Hubloo_V1_Item) -> Bool {
        switch item.content {
        case .userMessage(let message): !message.hidden
        case .agentText, .plan, .notice, .card: true
        case .toolCall(let call):
            isShown(call) && (ToolKinds.files.contains(call.name) || ToolKinds.messages.contains(call.name))
        case .turnEnded, nil: false
        }
    }

    /// What messages call the given sub-agents, by their handles.
    public static func directory(of agents: some Sequence<AgentEntry>) -> [String: String] {
        var directory: [String: String] = [:]
        for agent in agents {
            for handle in agent.handles { directory[handle] = agent.label }
        }
        return directory
    }

    /// The sub-agents started in the given items, by the id of their call.
    public static func agents(in items: [Hubloo_V1_Item]) -> [String: AgentEntry] {
        var agents: [String: AgentEntry] = [:]
        for item in items {
            guard case .toolCall(let call) = item.content, ToolKinds.agents.contains(call.name) else { continue }
            agents[call.toolUseID] = AgentEntry(call)
        }
        return agents
    }

    private func add(_ item: Hubloo_V1_Item, to assembly: inout Assembly) {
        switch item.content {
        case .userMessage(let message) where message.hidden:
            break
        case .userMessage(let message) where message.hasSender:
            assembly.append(
                .received(ReceivedMessage(id: item.id, text: message.text, sender: message.sender, isQueued: false)))
        case .userMessage(let message):
            assembly.addUser(
                UserRow(
                    id: item.id, itemID: item.id, text: message.text,
                    images: TranscriptImage.previews(message.images.map(\.data), of: item.id),
                    isAddressable: !message.clientMessageID.isEmpty,
                    cardAction: message.hasCardAction
                        ? CardActionLine(message.cardAction, in: assembly.card(message.cardAction.cardID)) : nil))
        case .agentText(let text):
            assembly.append(.agentText(id: item.id, text: text.text, followsLive: false))
        case .toolCall(let call):
            add(call, of: item, to: &assembly)
        case .plan(let plan):
            assembly.append(.plan(id: item.id, text: plan.text, followsLive: false))
        case .notice(let notice) where notice.kind == .compacted:
            assembly.append(.compaction(id: item.id, summary: notice.summary, idle: notice.idle))
        case .notice(let notice):
            assembly.append(.notice(id: item.id, text: NoticeText.line(of: notice)))
        case .card(let card):
            assembly.addCard(CardEntry(id: item.id, sessionID: item.sessionID, card: card))
        case .turnEnded, nil:
            break
        }
    }

    /// Whether a call takes a place among the rows: never one the chat hides, and none while the
    /// rows leave the work of the agent out.
    private func isShown(_ call: Hubloo_V1_ToolCall) -> Bool {
        showsToolsAndEdits && !ToolKinds.isHidden(call)
    }

    private func add(_ call: Hubloo_V1_ToolCall, of item: Hubloo_V1_Item, to assembly: inout Assembly) {
        if !isShown(call) { return }
        if ToolKinds.files.contains(call.name) {
            assembly.append(.file(id: item.id, call: call))
        } else if ToolKinds.agents.contains(call.name) {
            assembly.addAgent(AgentEntry(call), itemID: item.id)
        } else if ToolKinds.messages.contains(call.name) {
            assembly.addMessage(PeerMessage(call, id: item.id))
        } else {
            assembly.addTool(call, itemID: item.id)
        }
    }
}

/// TranscriptPrefix is the first rows of a session, which the items appended after the items they
/// come from leave as they are.
struct TranscriptPrefix {
    /// The number of items the rows come from.
    let itemCount: Int
    /// The number of rows.
    let rowCount: Int
}

extension Hubloo_V1_Item.OneOf_Content? {
    /// Whether the item is a message of the user.
    var isUserMessage: Bool {
        if case .userMessage = self { true } else { false }
    }
}

/// The rows being assembled, with the group of tool rows or agents still open, and the sub-agents
/// started and the cards shown so far, which name the messages after them.
private struct Assembly {
    var assembled = AssembledRows()
    /// The sub-agents known from out of the rows.
    let known: [String: String]
    /// The cards the rows before these showed, by their ids.
    let knownCards: [String: Hubloo_V1_Card]
    private var tools: (id: String, entries: [ToolEntry])?
    private var agents: (id: String, entries: [AgentEntry])?

    init(known: [String: String], cards: [String: Hubloo_V1_Card]) {
        self.known = known
        knownCards = cards
    }

    /// The card cardID, shown among these rows or before them.
    func card(_ cardID: String) -> Hubloo_V1_Card? {
        assembled.cards[cardID] ?? knownCards[cardID]
    }

    mutating func append(_ row: TranscriptRow) {
        closeGroups()
        assembled.rows.append(row)
    }

    /// Adds a message of the user; one that stands for the button of a card not seen so far is
    /// kept for the cards that come after it.
    mutating func addUser(_ user: UserRow) {
        append(.user(user))
        if user.cardAction?.isNamed == false { assembled.unresolved.append(assembled.rows.count - 1) }
    }

    /// Adds a card, which names the messages its buttons send.
    mutating func addCard(_ entry: CardEntry) {
        append(.card(entry))
        assembled.cards[entry.card.cardID] = entry.card
    }

    /// Adds a message, named by the sub-agents seen so far; one still unnamed is kept for the
    /// agents that come after it.
    mutating func addMessage(_ message: PeerMessage) {
        let directory = assembled.directory
        let message = message.resolved { directory[$0] ?? known[$0] }
        append(.peerMessage(message))
        if message.isUnresolved { assembled.unresolved.append(assembled.rows.count - 1) }
    }

    mutating func addTool(_ call: Hubloo_V1_ToolCall, itemID: String) {
        closeAgents()
        var group = tools ?? (itemID, [])
        if let last = group.entries.last, ToolPresentation.mergesReads(last.calls, call) {
            group.entries[group.entries.count - 1] = ToolEntry(id: last.id, calls: last.calls + [call])
        } else {
            group.entries.append(ToolEntry(id: itemID, calls: [call]))
        }
        tools = group
    }

    mutating func addAgent(_ agent: AgentEntry, itemID: String) {
        closeTools()
        var group = agents ?? (itemID, [])
        group.entries.append(agent)
        agents = group
        for handle in agent.handles { assembled.directory[handle] = agent.label }
    }

    mutating func closeGroups() {
        closeTools()
        closeAgents()
    }

    private mutating func closeTools() {
        if let tools { assembled.rows.append(.tools(id: tools.id, entries: tools.entries)) }
        tools = nil
    }

    private mutating func closeAgents() {
        if let agents { assembled.rows.append(.agents(id: agents.id, entries: agents.entries)) }
        agents = nil
    }
}

extension AgentEntry {
    /// The sub-agent of a call of the Agent tool.
    init(_ call: Hubloo_V1_ToolCall) {
        let input = ToolInput(call.inputJson)
        let task = input.string(anyOf: ["description", "prompt"]) ?? ""
        let name = input.string("subagent_type") ?? (task.isEmpty ? "Agent" : task)
        let nickname = input.string("name")
        self.init(
            id: call.toolUseID, name: name, task: task, status: ActivityStatus(call.status),
            prompt: input.string("prompt") ?? "",
            handles: [Self.agentID(in: call.output), nickname].compactMap { $0 },
            label: nickname ?? (input.string("description") ?? name), start: call.runningStart)
    }

    /// The id of the agent the result of its call gives, which messages to it name it by:
    /// "agentId: a45a20496a42c0c07 (…)".
    static func agentID(in output: String) -> String? {
        guard let marker = output.range(of: "agentId: ") else { return nil }
        let id = output[marker.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return id.isEmpty ? nil : String(id)
    }
}

extension ActivityStatus {
    /// The icon of the state of a call.
    init(_ status: Hubloo_V1_ToolCallStatus) {
        switch status {
        case .succeeded: self = .done
        case .failed, .refused: self = .failed
        case .running, .unspecified, .UNRECOGNIZED: self = .working
        }
    }
}
