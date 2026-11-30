import Foundation
import Kit

/// PermissionPrompt is what the dock that replaces the composer asks, read from the question the
/// agent waits an answer for.
public struct PermissionPrompt: Sendable, Equatable {
    /// What answers the prompt offers.
    public enum Kind: Sendable, Equatable {
        /// A tool to allow: Autoriser, Toujours, Refuser.
        case tool
        /// A plan to validate: Lancer, Modifier, Refuser.
        case plan
        /// A question of the agent. Until the service carries the answers, it is allowed or
        /// refused like a tool, without its options.
        case question
    }

    /// The request the answer goes to.
    public let requestID: String
    public let kind: Kind
    /// The question, short and without any helper sentence.
    public let question: String
    /// What it is about: a command, a file, an address, a plan.
    public let subject: String?
    /// Whether the subject is code, set in the monospaced style.
    public let isCode: Bool

    /// The prompt of the given request.
    public init(_ request: Hubloo_V1_PermissionRequest) {
        requestID = request.requestID
        let input = ToolInput(request.inputJson)
        let reading = Self.read(tool: request.toolName, input: input)
        kind = reading.kind
        question = reading.question
        subject = reading.subject
        isCode = reading.isCode
    }

    private struct Reading {
        var kind = Kind.tool
        var question: String
        var subject: String?
        var isCode = true
    }

    private static func read(tool: String, input: ToolInput) -> Reading {
        switch tool {
        case "ExitPlanMode":
            return plan(input.string("plan") ?? "")
        case "AskUserQuestion":
            return question(input.objects("questions").first)
        case "Bash":
            return Reading(question: "Exécuter cette commande ?", subject: input.string("command"))
        case "Write":
            return Reading(question: "Créer ce fichier ?", subject: input.string(anyOf: ["file_path", "path"]))
        case "Edit", "MultiEdit", "NotebookEdit":
            return Reading(
                question: "Modifier ce fichier ?", subject: input.string(anyOf: ["file_path", "notebook_path"]))
        case "WebFetch":
            return Reading(question: "Ouvrir cette page ?", subject: input.string("url"))
        case "WebSearch":
            return Reading(question: "Chercher sur le web ?", subject: input.string("query"), isCode: false)
        default:
            return Reading(question: "Utiliser \(ToolName(tool).label) ?")
        }
    }

    private static func plan(_ markdown: String) -> Reading {
        let outline = PlanOutline(markdown: markdown)
        let count = outline.steps.count
        let steps = count > 1 ? "\(count) étapes" : nil
        let subject = [outline.title, steps].compactMap { $0 }.joined(separator: " · ")
        return Reading(
            kind: .plan, question: "Valider le plan ?", subject: subject.isEmpty ? nil : subject, isCode: false)
    }

    private static func question(_ first: ToolInput?) -> Reading {
        Reading(
            kind: .question, question: first?.string("header") ?? "Question",
            subject: first?.string("question"), isCode: false)
    }
}

/// ToolName reads the name of a tool: a built-in tool, or a tool of an MCP server named
/// mcp__server__tool.
public struct ToolName: Sendable, Equatable {
    /// The MCP server, for a tool of one.
    public let server: String?
    /// The tool.
    public let tool: String

    /// The parts of the given name.
    public init(_ name: String) {
        let parts = name.components(separatedBy: "__")
        if parts.count >= 3, parts[0] == "mcp" {
            server = parts[1]
            tool = parts.dropFirst(2).joined(separator: "__")
        } else {
            server = nil
            tool = name
        }
    }

    /// The name as written for the user: "github · create_pull_request", or the tool alone.
    public var label: String {
        server.map { "\($0) · \(tool)" } ?? tool
    }
}
