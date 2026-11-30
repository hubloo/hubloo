import Composer
import DesignSystem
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
    /// The messages waiting in the outbox.
    public var queued: [QueuedMessage] = []

    public init(
        agentID: String = "", pending: [UserRow] = [],
        queued: [QueuedMessage] = []
    ) {
        self.agentID = agentID
        self.pending = pending
        self.queued = queued
    }

    /// The rows of the given items, in their order, the last text among them following its live
    /// text; then the streaming row of the text of items not received yet, the pending messages and
    /// the queued ones.
    public func rows(for items: [Hubloo_V1_Item]) -> [TranscriptRow] {
        var assembly = Assembly()
        for item in items where item.agentID == agentID {
            add(item, to: &assembly)
        }
        assembly.closeGroups()
        var rows = assembly.rows
        if let last = rows.lastIndex(where: \.isText) { rows[last] = rows[last].followingLive() }
        rows.append(.streaming)
        rows += pending.map { .user($0) }
        rows += queued.map { .queued($0) }
        return rows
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
        case .userMessage(let message):
            assembly.append(.user(UserRow(id: item.id, itemID: item.id, text: message.text)))
        case .agentText(let text):
            assembly.append(.agentText(id: item.id, text: text.text, followsLive: false))
        case .toolCall(let call):
            add(call, of: item, to: &assembly)
        case .plan(let plan):
            assembly.append(.plan(id: item.id, text: plan.text, followsLive: false))
        case .notice(let notice):
            assembly.append(.notice(id: item.id, text: notice.text))
        case .turnEnded, nil:
            break
        }
    }

    private func add(_ call: Hubloo_V1_ToolCall, of item: Hubloo_V1_Item, to assembly: inout Assembly) {
        if ToolKinds.isHidden(call) { return }
        if ToolKinds.files.contains(call.name) {
            assembly.append(.file(id: item.id, call: call))
        } else if ToolKinds.agents.contains(call.name) {
            assembly.addAgent(AgentEntry(call), itemID: item.id)
        } else {
            assembly.addChip(call, itemID: item.id)
        }
    }
}

/// The rows being assembled, with the group of chips or agents still open.
private struct Assembly {
    var rows: [TranscriptRow] = []
    private var chips: (id: String, entries: [ToolEntry])?
    private var agents: (id: String, entries: [AgentEntry])?

    mutating func append(_ row: TranscriptRow) {
        closeGroups()
        rows.append(row)
    }

    mutating func addChip(_ call: Hubloo_V1_ToolCall, itemID: String) {
        closeAgents()
        var group = chips ?? (itemID, [])
        if let last = group.entries.last, ToolPresentation.mergesReads(last.calls, call) {
            group.entries[group.entries.count - 1] = ToolEntry(id: last.id, calls: last.calls + [call])
        } else {
            group.entries.append(ToolEntry(id: itemID, calls: [call]))
        }
        chips = group
    }

    mutating func addAgent(_ agent: AgentEntry, itemID: String) {
        closeChips()
        var group = agents ?? (itemID, [])
        group.entries.append(agent)
        agents = group
    }

    mutating func closeGroups() {
        closeChips()
        closeAgents()
    }

    private mutating func closeChips() {
        if let chips { rows.append(.tools(id: chips.id, entries: chips.entries)) }
        chips = nil
    }

    private mutating func closeAgents() {
        if let agents { rows.append(.agents(id: agents.id, entries: agents.entries)) }
        agents = nil
    }
}

extension AgentEntry {
    /// The sub-agent of a call of the Agent tool.
    init(_ call: Hubloo_V1_ToolCall) {
        let input = ToolInput(call.inputJson)
        let task = input.string(anyOf: ["description", "prompt"]) ?? ""
        self.init(
            id: call.toolUseID, name: input.string("subagent_type") ?? (task.isEmpty ? "Agent" : task), task: task,
            status: ActivityStatus(call.status))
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
