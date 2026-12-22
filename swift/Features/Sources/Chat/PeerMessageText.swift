import DesignSystem
import Foundation
import Kit

/// PeerMessageContent is what a card of a message between agents shows: its frame, its text and
/// the text of its well, each with the key its Markdown renders and folds its code by.
struct PeerMessageContent {
    var card: ConversationLayouts.PeerMessageCard
    let text: String
    let textKey: String
    /// The reply, or why the message was not delivered; nil for neither.
    let reply: String?
    let replyKey: String
}

/// PeerMessageText writes the cards of the messages between agents in the language of the user:
/// the header names the agent at the other end, so a prompt the agent of the session wrote never
/// reads as a message of the user.
enum PeerMessageText {
    /// What the card of a row of a message between agents shows, nil for any other row.
    static func content(of row: TranscriptRow) -> PeerMessageContent? {
        switch row {
        case .agentPrompt(let id, let text):
            PeerMessageContent(
                card: .init(header: String(localized: "Sent by the main agent", bundle: #bundle)), text: text,
                textKey: id, reply: nil, replyKey: "")
        case .received(let message):
            PeerMessageContent(
                card: .init(header: header(message.sender), status: message.isQueued ? .pending : nil),
                text: message.text, textKey: message.id, reply: nil, replyKey: "")
        case .peerMessage(let message):
            PeerMessageContent(
                card: card(message), text: message.text, textKey: message.id,
                reply: message.failure ?? message.reply, replyKey: replyKey(message.id))
        default:
            nil
        }
    }

    /// The keys of the texts of a row that render as Markdown here: those of a card, and the
    /// prompts of a block of sub-agents.
    static func textKeys(of row: TranscriptRow) -> [String] {
        switch row {
        case .agentPrompt(let id, _): [id]
        case .received(let message): [message.id]
        case .peerMessage(let message): [message.id, replyKey(message.id)]
        case .agents(_, let entries): entries.map { promptKey($0.id) }
        default: []
        }
    }

    /// The key of the prompt of a sub-agent, open under its line.
    static func promptKey(_ agentID: String) -> String { "prompt-\(agentID)" }

    private static func replyKey(_ id: String) -> String { "\(id)-reply" }

    /// The header of a message sent in place of the user. The service names the agents that drive an
    /// execution, or review it, in English, as it titles their sessions: they read in the language of
    /// the user here.
    private static func header(_ sender: Hubloo_V1_MessageSender) -> String {
        switch sender.name {
        case "Orchestrator" where !sender.sessionID.isEmpty:
            String(localized: "Sent by the orchestrator", bundle: #bundle)
        case "Reviewer" where !sender.sessionID.isEmpty:
            String(localized: "Sent by the reviewer", bundle: #bundle)
        default: String(localized: "Sent by \(sender.name)", bundle: #bundle)
        }
    }

    /// The frame of a message the agent sent: to whom, and the title of the reply it got or of why
    /// it was not delivered.
    private static func card(_ message: PeerMessage) -> ConversationLayouts.PeerMessageCard {
        let header: String
        var replyHeader = String(localized: "Reply", bundle: #bundle)
        switch message.recipient {
        case .mainAgent:
            header = String(localized: "To the main agent", bundle: #bundle)
        case .agent(_, let label?):
            header = String(localized: "To \(label)", bundle: #bundle)
            replyHeader = String(localized: "Reply from \(label)", bundle: #bundle)
        case .agent(let handle, nil) where !isAgentID(handle):
            header = String(localized: "To \(handle)", bundle: #bundle)
            replyHeader = String(localized: "Reply from \(handle)", bundle: #bundle)
        case .agent:
            header = String(localized: "To a sub-agent", bundle: #bundle)
        case .unknown:
            header = String(localized: "To an agent", bundle: #bundle)
        }
        if message.failure != nil { replyHeader = String(localized: "Not delivered", bundle: #bundle) }
        return ConversationLayouts.PeerMessageCard(header: header, replyHeader: replyHeader, status: message.status)
    }

    /// Whether a handle is the id the SDK gives a sub-agent, which means nothing to the reader:
    /// "a45a20496a42c0c07".
    private static func isAgentID(_ handle: String) -> Bool {
        handle.count >= 16 && handle.first == "a" && handle.dropFirst().allSatisfy(\.isHexDigit)
    }

    /// What VoiceOver reads of a card: its header, its text and its reply.
    static func accessibility(_ content: PeerMessageContent) -> String {
        let reply = content.reply.map { [content.card.replyHeader, $0] } ?? []
        return ([content.card.header, content.text] + reply).filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
