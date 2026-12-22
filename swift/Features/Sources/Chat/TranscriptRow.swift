import Composer
import DesignSystem
import FeatureCore
import Foundation
import Kit

/// TranscriptRow is one row of the conversation as the chat lays it out: a message, a group of
/// tool rows, a file card, a group of sub-agents, a plan, a card the agent shows.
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
    /// The prompt the agent of the session sent the sub-agent whose chat is open, at its top.
    case agentPrompt(id: String, text: String)
    /// A message the agent sent another agent, with the reply it got.
    case peerMessage(PeerMessage)
    /// A message another agent, or the service, sent the agent of the session.
    case received(ReceivedMessage)
    /// A plan the agent proposes, in Markdown; the last one follows its live text too.
    case plan(id: String, text: String, followsLive: Bool)
    /// A line of the service.
    case notice(id: String, text: String)
    /// The mark where the agent compacted the conversation, with the summary it reads in place of
    /// the rows above, empty while unknown; idle when the service had the agent compact it while it
    /// was idle, before the cache of the model expired.
    case compaction(id: String, summary: String, idle: Bool)
    /// A message of the user waiting in the queue of the agent, which shows after the
    /// conversation until the agent takes it.
    case queued(QueuedMessage)
    /// A card the agent shows, through a tool of the service.
    case card(CardEntry)
    /// What the app says at the top of a chat of a task, above its first message: no message, and
    /// nothing the agent wrote or read.
    case opening(TaskOpening)
    /// The text streaming into items not received yet.
    case streaming

    public var id: String {
        switch self {
        case .user(let row): row.id
        case .agentText(let id, _, _), .plan(let id, _, _), .tools(let id, _), .file(let id, _), .agents(let id, _),
            .notice(let id, _), .compaction(let id, _, _):
            id
        case .agentPrompt(let id, _): id
        case .peerMessage(let message): message.id
        case .received(let message): message.isQueued ? "queued:\(message.id)" : message.id
        case .card(let entry): entry.id
        case .queued(let message): "queued:\(message.id)"
        case .opening: "opening"
        case .streaming: "streaming"
        }
    }

    /// Whether the row is text of the agent or a plan, which live text extends.
    /// Whether the row follows the live text of its item.
    var followsLiveText: Bool {
        switch self {
        case .agentText(_, _, let follows), .plan(_, _, let follows): follows
        default: false
        }
    }

    var isText: Bool {
        switch self {
        case .agentText, .plan: true
        default: false
        }
    }

    /// Whether the row comes from an item of the session, rather than from a message not received
    /// yet, the text streaming, what the app says of a task or the prompt of a sub-agent, which its chat
    /// shows before its items come.
    var isItem: Bool {
        switch self {
        case .streaming, .queued, .agentPrompt, .opening: false
        case .user(let user): user.isConfirmed
        case .received(let message): !message.isQueued
        default: true
        }
    }

    /// The row following its live text, or not.
    func followingLive(_ follows: Bool = true) -> TranscriptRow {
        switch self {
        case .agentText(let id, let text, _): .agentText(id: id, text: text, followsLive: follows)
        case .plan(let id, let text, _): .plan(id: id, text: text, followsLive: follows)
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
    /// The previews of the images it carries, in their order.
    public let images: [TranscriptImage]
    /// Whether the service knows the message by the identifier the app gave it, which a rewind and
    /// a fork name it by; a message imported from the history has none.
    public let isAddressable: Bool
    /// The button of a card the user sent the message by clicking, nil for a message they typed:
    /// its text is the sentence the agent was given, and the row draws one grey line instead.
    public let cardAction: CardActionLine?

    public init(
        id: String, itemID: String?, text: String, images: [TranscriptImage] = [], isAddressable: Bool = true,
        cardAction: CardActionLine? = nil
    ) {
        self.id = id
        self.itemID = itemID
        self.text = text
        self.images = images
        self.isAddressable = isAddressable
        self.cardAction = cardAction
    }

    /// What the row says of the message: its text, or the line of the button of a card it stands
    /// for, which says "A button of a card" until the card is known, never the sentence the agent
    /// was given.
    public var shownText: String {
        guard let cardAction else { return text }
        return cardAction.line ?? CardActionLine.unknownLine
    }

    /// The same message, its button named in the cards known; itself when it stands for no button,
    /// or its button is named already.
    func naming(in cards: [String: Hubloo_V1_Card]) -> UserRow {
        guard let cardAction, !cardAction.isNamed, let card = cards[cardAction.cardID] else { return self }
        let ref = Hubloo_V1_CardActionRef.with {
            $0.cardID = cardAction.cardID
            $0.actionID = cardAction.actionID
        }
        return UserRow(
            id: id, itemID: itemID, text: text, images: images, isAddressable: isAddressable,
            cardAction: CardActionLine(ref, in: card))
    }

    /// The row of a message the service has not reflected yet, showing the previews the app made.
    public init(pending message: PendingMessage) {
        self.init(
            id: message.clientMessageID, itemID: nil, text: message.text,
            images: TranscriptImage.previews(message.images.map(\.preview), of: message.clientMessageID))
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

/// TranscriptImage is the preview of an image a message carried, named by its message and its
/// place in it: the previews of a message never change, so the name alone compares them and keeps
/// their decoded image (`RowImages`).
public struct TranscriptImage: Equatable, Sendable {
    public let key: String
    public let data: Data

    public init(key: String, data: Data) {
        self.key = key
        self.data = data
    }

    public static func == (lhs: TranscriptImage, rhs: TranscriptImage) -> Bool {
        lhs.key == rhs.key
    }

    /// The previews of the message owner, in their order.
    static func previews(_ previews: [Data], of owner: String) -> [TranscriptImage] {
        previews.enumerated().map { TranscriptImage(key: "\(owner)/\($0.offset)", data: $0.element) }
    }

    /// The image decoded, from the images decoded already when it is among them; nil when its data
    /// is no image.
    var decoded: RowImage? {
        RowImages.shared.image(for: key, data: data)
    }
}

/// ToolEntry is one tool row: a tool call, or consecutive reads of files merged into "N fichiers
/// lus".
public struct ToolEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let calls: [Hubloo_V1_ToolCall]
    /// Whether a call of the entry still runs.
    public var isRunning: Bool { calls.contains { $0.status == .running } }

    /// The call of the entry that runs since the earliest start, with that start, which the clock of
    /// the entry counts from: reads merged in one line count from the one still running. Nil while
    /// none runs, or none started yet, as a call that waits for the user.
    var runningSince: (call: Hubloo_V1_ToolCall, start: Date)? {
        calls.compactMap { call in call.runningStart.map { (call, $0) } }.min { $0.1 < $1.1 }
    }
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
    /// The whole prompt the agent sent it, empty when the call carries none.
    public let prompt: String
    /// The names a message reaches it by: the id of the agent its result gives, and the name the
    /// call gave it.
    public let handles: [String]
    /// What a message to it calls it: the name the call gave it, else what it was asked.
    public let label: String
    /// When it started, which its clock counts from while it works; nil when it does not work, or
    /// the service does not say.
    public var start: Date?
}

extension Hubloo_V1_ToolCall {
    /// When the call started, while it runs: nil once it is done, while it waits for the user, and
    /// from a service that does not tell it.
    var runningStart: Date? {
        status == .running && hasStartTime ? startTime.date : nil
    }
}

/// ToolKinds sorts the tools by how the chat shows them.
enum ToolKinds {
    /// The tools that change a file, shown as cards.
    static let files: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]
    /// The tools that start a sub-agent.
    static let agents: Set<String> = ["Agent", "Task"]
    /// The tools through which an agent writes to another, shown as messages: SendMessage reaches
    /// an agent by its name, SubagentHandback hands a report to the agent that started the sender.
    static let messages: Set<String> = ["SendMessage", "SubagentHandback"]
    /// The tools never shown in the chat: the tasks go to the inspector and the plan to its card.
    static let hidden: Set<String> = ["TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet", "ExitPlanMode"]
    /// The MCP server of the service, whose tools work unseen: those of the cards show their card,
    /// an item of its own.
    static let serviceServer = "hubloo"

    static func isHidden(_ call: Hubloo_V1_ToolCall) -> Bool {
        let name = ToolName(call.name)
        return name.server == serviceServer || hidden.contains(name.tool)
    }
}
