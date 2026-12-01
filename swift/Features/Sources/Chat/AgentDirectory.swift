import Foundation
import Kit

/// AgentDirectory keeps what messages call the sub-agents of a session, by their handles, from the
/// items of its own agent, for the chat of a sub-agent: a sibling started after the chat opened,
/// or whose id comes with the result of its call, gets its name. The items come again at each
/// change; it reads those appended since the last time and the calls of the agents it found, never
/// every item, but when items came before them or went.
@MainActor
final class AgentDirectory {
    private var source: [Hubloo_V1_Item] = []
    /// The calls of the agents among the items, by their index, and what they say of their agent.
    private var agents: [AgentCall] = []
    private var directory: [String: String] = [:]

    /// What messages call the sub-agents started in items.
    func directory(of items: [Hubloo_V1_Item]) -> [String: String] {
        if SameStorage.same(source[...], items[...]) { return directory }
        // The items held stand where they stood when the first and the last of them do, and each
        // call of an agent is still the item it was: a reload may keep both ends and change the
        // middle.
        let appended =
            !source.isEmpty && items.count >= source.count && items.first?.id == source.first?.id
            && items[source.count - 1].id == source.last?.id
            && agents.allSatisfy { items[$0.index].id == $0.itemID }
        if !appended { agents = [] }
        var changed = !appended
        for slot in agents.indices {
            guard case .toolCall(let call) = items[agents[slot].index].content, call != agents[slot].call else {
                continue
            }
            agents[slot] = AgentCall(index: agents[slot].index, item: items[agents[slot].index], call: call)
            changed = true
        }
        for index in (appended ? source.count : 0)..<items.count {
            guard case .toolCall(let call) = items[index].content, ToolKinds.agents.contains(call.name) else {
                continue
            }
            agents.append(AgentCall(index: index, item: items[index], call: call))
            changed = true
        }
        source = items
        if changed { directory = TranscriptBuilder.directory(of: agents.map(\.entry)) }
        return directory
    }
}

/// AgentCall is a call of the Agent tool among the items, and what it says of its agent.
private struct AgentCall {
    let index: Int
    /// The id of the item of the call, which tells the call still stands at index.
    let itemID: String
    let call: Hubloo_V1_ToolCall
    let entry: AgentEntry

    init(index: Int, item: Hubloo_V1_Item, call: Hubloo_V1_ToolCall) {
        self.index = index
        itemID = item.id
        self.call = call
        entry = AgentEntry(call)
    }
}
