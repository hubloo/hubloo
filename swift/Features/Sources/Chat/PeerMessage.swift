import Composer
import DesignSystem
import Foundation
import Kit

/// PeerMessage is a message the agent sent another agent: a call of a tool such as SendMessage.
public struct PeerMessage: Equatable, Sendable {
    /// The id of the item of the call.
    public let id: String
    public var recipient: PeerRecipient
    public let text: String
    /// The reply the tool brought back, nil for none.
    public let reply: String?
    /// Why the message was not delivered, nil when it was or while it goes.
    public let failure: String?
    public let status: ActivityStatus
}

/// PeerRecipient is the agent a message goes to.
public enum PeerRecipient: Equatable, Sendable {
    /// The agent of the session, which started the sender.
    case mainAgent
    /// A sub-agent, by the id or the name the message gives, and what the call that started it
    /// calls it once found.
    case agent(String, label: String?)
    /// An agent the call does not say: its input could not be read.
    case unknown
}

/// ReceivedMessage is a message given to the agent of the session in place of the user: the agent of
/// another session wrote it, or the service.
public struct ReceivedMessage: Equatable, Sendable {
    /// The id of its item.
    public let id: String
    public let text: String
    public let sender: Hubloo_V1_MessageSender
    /// Whether it still waits in the queue of the agent, after the conversation.
    public let isQueued: Bool
}

extension PeerMessage {
    /// The name the agent of the session goes by in a message.
    static let mainAgentName = "main"

    /// The message of a call of SendMessage or SubagentHandback.
    init(_ call: Hubloo_V1_ToolCall, id: String) {
        let input = ToolInput(call.inputJson)
        let handle = input.string("to") ?? ""
        let recipient: PeerRecipient =
            if call.name == "SubagentHandback" || handle == Self.mainAgentName {
                .mainAgent
            } else if handle.isEmpty {
                .unknown
            } else {
                .agent(handle, label: nil)
            }
        let outcome = PeerOutcome(output: call.output, status: call.status)
        self.init(
            id: id, recipient: recipient, text: Self.text(of: input), reply: outcome.reply, failure: outcome.failure,
            status: outcome.failure == nil ? ActivityStatus(call.status) : .failed)
    }

    /// The text of a message: its words, or for a request of the protocol of a team, what it asks
    /// or answers, then its reason.
    private static func text(of input: ToolInput) -> String {
        if let text = input.string("message") { return text }
        guard let request = input.object("message") else { return "" }
        let approves = request.bool("approve") ?? false
        let title: String? =
            switch request.string("type") {
            case "shutdown_request": String(localized: "Shutdown requested", bundle: #bundle)
            case "shutdown_response":
                if approves {
                    String(localized: "Shutdown approved", bundle: #bundle)
                } else {
                    String(localized: "Shutdown denied", bundle: #bundle)
                }
            case "plan_approval_response":
                if approves {
                    String(localized: "Plan approved", bundle: #bundle)
                } else {
                    String(localized: "Plan rejected", bundle: #bundle)
                }
            case let type: type
            }
        return [title, request.string(anyOf: ["reason", "feedback", "content"])]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The message with the label of its recipient found among the sub-agents, by their handles.
    func resolved(by label: (String) -> String?) -> PeerMessage {
        guard case .agent(let handle, nil) = recipient, let label = label(handle) else { return self }
        var message = self
        message.recipient = .agent(handle, label: label)
        return message
    }

    /// Whether the recipient is a sub-agent whose label is still to find.
    var isUnresolved: Bool {
        if case .agent(_, nil) = recipient { true } else { false }
    }
}

/// PeerOutcome is what the result of a message says: the reply it brings, or why the message was
/// not delivered.
struct PeerOutcome: Equatable {
    var reply: String?
    var failure: String?
}

extension PeerOutcome {
    /// The tool answers a line of JSON saying whether the message went, `{"success":false,…}` with
    /// the reason when it did not, then the report of the recipient when the call waited for it.
    /// Some versions put that report in the `message` of the JSON instead, after a line naming the
    /// agent. A call still running says nothing; a result without that line is the reply itself.
    init(output: String, status: Hubloo_V1_ToolCallStatus) {
        let output = output.trimmingCharacters(in: .whitespacesAndNewlines)
        switch status {
        case .succeeded: break
        case .failed, .refused:
            failure = Self.error(output)
            return
        case .running, .unspecified, .UNRECOGNIZED: return
        }
        guard !output.isEmpty else { return }
        let first = output.prefix { $0 != "\n" }
        guard first.hasPrefix("{"),
            let status = (try? JSONSerialization.jsonObject(with: Data(first.utf8))) as? [String: Any]
        else {
            reply = output
            return
        }
        let message = (status["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if status["success"] as? Bool == false {
            failure = message.isEmpty ? nil : message
            return
        }
        let rest = output.dropFirst(first.count).trimmingCharacters(in: .whitespacesAndNewlines)
        let lead = message.prefix { $0 != "\n" }
        if message.contains("your message was not delivered") {
            // The agent could not be resumed: its last report may come, from its saved transcript.
            failure = Self.firstSentence(String(lead))
        }
        if !rest.isEmpty {
            reply = rest
        } else if lead.hasSuffix("Result:") || lead.hasSuffix("saved transcript:") {
            let report = message.dropFirst(lead.count).trimmingCharacters(in: .whitespacesAndNewlines)
            reply = report.isEmpty ? nil : report
        }
    }

    /// The error of a failed call, without the tags the SDK wraps it in.
    private static func error(_ output: String) -> String? {
        let text = output.replacingOccurrences(of: "<tool_use_error>", with: "")
            .replacingOccurrences(of: "</tool_use_error>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func firstSentence(_ text: String) -> String {
        guard let end = text.range(of: ". ") else { return text }
        return String(text[..<end.lowerBound]) + "."
    }
}
