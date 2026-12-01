import Composer
import DesignSystem
import Foundation
import Kit

/// TranscriptRow is one row of the conversation as the chat lays it out: a message, a group of
/// tool rows, a file card, a group of sub-agents, a plan.
public enum TranscriptRow: Identifiable, Equatable, Sendable {
    /// A message of the user; a pending one has no item yet.
    case user(UserRow)
    /// Text of the agent; the last one of the conversation follows the text streamed since its
    /// item.
    case agentText(id: String, text: String, followsLive: Bool)
    /// Consecutive small actions, one line each.
    case tools(id: String, entries: [ToolEntry])
    /// A file the agent created or changed.
    case file(id: String, call: Hubloo_V1_ToolCall)
    /// Consecutive sub-agents, grouped in one block.
    case agents(id: String, entries: [AgentEntry])
    /// A plan the agent proposes, in Markdown; the last one follows its live text too.
    case plan(id: String, text: String, followsLive: Bool)
    /// A line of the service.
    case notice(id: String, text: String)
    /// The mark where the agent compacted the conversation, with the summary it reads in place of
    /// the rows above, empty while unknown.
    case compaction(id: String, summary: String)
    /// A message waiting in the outbox for the turn to end.
    case queued(QueuedMessage)
    /// The text streaming into items not received yet.
    case streaming

    public var id: String {
        switch self {
        case .user(let row): row.id
        case .agentText(let id, _, _), .plan(let id, _, _), .tools(let id, _), .file(let id, _), .agents(let id, _),
            .notice(let id, _), .compaction(let id, _):
            id
        case .queued(let message): message.id.uuidString
        case .streaming: "streaming"
        }
    }

    /// Whether the row is text of the agent or a plan, which live text extends.
    var isText: Bool {
        switch self {
        case .agentText, .plan: true
        default: false
        }
    }

    /// Whether the row comes from an item of the session, rather than from a message not received
    /// yet or the text streaming.
    var isItem: Bool {
        switch self {
        case .streaming, .queued: false
        case .user(let user): user.isConfirmed
        default: true
        }
    }

    /// The row following its live text.
    func followingLive() -> TranscriptRow {
        switch self {
        case .agentText(let id, let text, _): .agentText(id: id, text: text, followsLive: true)
        case .plan(let id, let text, _): .plan(id: id, text: text, followsLive: true)
        default: self
        }
    }
}

/// UserRow is a message of the user.
public struct UserRow: Equatable, Sendable {
    public let id: String
    /// The item of the message; nil while it is pending.
    public let itemID: String?
    public let text: String
    /// Whether the service knows the message by the identifier the app gave it, which a rewind and
    /// a fork name it by; a message imported from the history has none.
    public let isAddressable: Bool

    public init(id: String, itemID: String?, text: String, isAddressable: Bool = true) {
        self.id = id
        self.itemID = itemID
        self.text = text
        self.isAddressable = isAddressable
    }

    /// The row of a message the service has not reflected yet.
    public init(pending message: PendingMessage) {
        self.init(id: message.clientMessageID, itemID: nil, text: message.text)
    }

    /// Whether the message was confirmed by the service, and so can be rewound to or forked from.
    public var isConfirmed: Bool { itemID != nil }

    /// Whether the conversation can go back to the message, or start again from it.
    public var canGoBack: Bool { isConfirmed && isAddressable }

    /// The actions of its bubble: copy alone for a message the service cannot name.
    public var actions: [UserMessageAction] {
        canGoBack ? UserMessageAction.allCases : [.copy]
    }
}

/// ToolEntry is one tool row: a tool call, or consecutive reads of files merged into "N fichiers
/// lus".
public struct ToolEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let calls: [Hubloo_V1_ToolCall]

    /// Whether a call of the entry still runs.
    public var isRunning: Bool { calls.contains { $0.status == .running } }
}

/// AgentEntry is a sub-agent the agent started.
public struct AgentEntry: Identifiable, Equatable, Sendable {
    /// The id of the call that started it, which the items of the sub-agent carry as their agent.
    public let id: String
    /// Its name: its type, such as Explore, or what it was asked.
    public let name: String
    /// What it was asked to do.
    public let task: String
    public let status: ActivityStatus
}

/// ToolKinds sorts the tools by how the chat shows them.
enum ToolKinds {
    /// The tools that change a file, shown as cards.
    static let files: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]
    /// The tools that start a sub-agent.
    static let agents: Set<String> = ["Agent", "Task"]
    /// The tools never shown in the chat: the tasks go to the inspector, the plan to its card, and
    /// the tools of the app work unseen.
    static let hidden: Set<String> = [
        "TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet", "ExitPlanMode", "set_title", "complete_session",
    ]

    static func isHidden(_ call: Hubloo_V1_ToolCall) -> Bool {
        hidden.contains(ToolName(call.name).tool)
    }
}
