import DesignSystem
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
        /// Questions of the agent, answered with options chosen or in the user's own words, or
        /// refused.
        case questions([DockQuestion])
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

    /// The prompt of the given request. A service that does not say what the request asks for is
    /// read from the name of its tool.
    public init(_ request: Hubloo_V1_PermissionRequest) {
        requestID = request.requestID
        let input = ToolInput(request.inputJson)
        let reading: Reading
        switch request.kind {
        case .question:
            let carried = request.questions.enumerated().map { DockQuestion(index: $0.offset, $0.element) }
            reading = Self.questions(carried.isEmpty ? Self.questions(in: input) : carried)
        case .plan:
            reading = Self.plan(request.plan.isEmpty ? input.string("plan") ?? "" : request.plan)
        case .tool, .unspecified, .UNRECOGNIZED:
            reading = Self.read(tool: request.toolName, input: input)
        }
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
            return questions(questions(in: input))
        case "Bash":
            return Reading(
                question: String(localized: "Run this command?", bundle: #bundle), subject: input.string("command"))
        case "Write":
            return Reading(
                question: String(localized: "Create this file?", bundle: #bundle),
                subject: input.string(anyOf: ["file_path", "path"]))
        case "Edit", "MultiEdit", "NotebookEdit":
            return Reading(
                question: String(localized: "Edit this file?", bundle: #bundle),
                subject: input.string(anyOf: ["file_path", "notebook_path"]))
        case "WebFetch":
            return Reading(
                question: String(localized: "Open this page?", bundle: #bundle), subject: input.string("url"))
        case "WebSearch":
            return Reading(
                question: String(localized: "Search the web?", bundle: #bundle), subject: input.string("query"),
                isCode: false)
        default:
            return Reading(question: String(localized: "Use \(ToolName(tool).label)?", bundle: #bundle))
        }
    }

    private static func plan(_ markdown: String) -> Reading {
        let outline = PlanOutline(markdown: markdown)
        let count = outline.steps.count
        let steps = count > 1 ? String(localized: "\(count) steps", bundle: #bundle) : nil
        let subject = [outline.title, steps].compactMap { $0 }.joined(separator: " · ")
        return Reading(
            kind: .plan, question: String(localized: "Approve the plan?", bundle: #bundle),
            subject: subject.isEmpty ? nil : subject, isCode: false)
    }

    private static func questions(_ questions: [DockQuestion]) -> Reading {
        Reading(kind: .questions(questions), question: "", subject: nil, isCode: false)
    }

    /// The questions of the input of AskUserQuestion, for a service that does not carry them.
    private static func questions(in input: ToolInput) -> [DockQuestion] {
        input.objects("questions").enumerated().map { index, question in
            DockQuestion(
                id: index, header: question.string("header") ?? "", question: question.string("question") ?? "",
                options: question.objects("options").map {
                    DockQuestion.Option(label: $0.string("label") ?? "", description: $0.string("description") ?? "")
                },
                isMultiSelect: question.bool("multiSelect") ?? false)
        }
    }
}

extension DockQuestion {
    /// The question of the agent at index of its request.
    init(index: Int, _ question: Hubloo_V1_Question) {
        self.init(
            id: index, header: question.header, question: question.question,
            options: question.options.map { DockQuestion.Option(label: $0.label, description: $0.description_p) },
            isMultiSelect: question.multiSelect)
    }
}

/// QuestionAnswers turns what the user chose and wrote in the question dock into the answers of
/// the service.
public enum QuestionAnswers {
    /// The answers, one per question in order: the labels of its options chosen, by their position,
    /// and its text when written.
    public static func answers(
        to questions: [DockQuestion], choices: [Int: Set<Int>], texts: [Int: String]
    ) -> [Hubloo_V1_QuestionAnswer] {
        questions.map { question in
            var answer = Hubloo_V1_QuestionAnswer()
            answer.question = question.question
            let chosen = choices[question.id, default: []]
            answer.labels = question.options.enumerated().filter { chosen.contains($0.offset) }.map(\.element.label)
            answer.text = texts[question.id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
            return answer
        }
    }

    /// Whether every question has an answer: an option chosen or a text written.
    public static func isComplete(_ questions: [DockQuestion], choices: [Int: Set<Int>], texts: [Int: String])
        -> Bool
    {
        answers(to: questions, choices: choices, texts: texts).allSatisfy { !$0.labels.isEmpty || !$0.text.isEmpty }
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
