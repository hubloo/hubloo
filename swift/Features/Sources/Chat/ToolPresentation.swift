import Composer
import DesignSystem
import Foundation
import Kit

/// ToolDetail is what a tool row opens below it.
public enum ToolDetail: Equatable, Sendable {
    /// Files, each with a grey value: the files read.
    case files([DetailEntry])
    /// Lines of a result, a few of them, then "+ N autres": a search, the pages of the web.
    case lines([DetailEntry], more: Int)
    /// The output of a command, the command in full.
    case output(command: String?, lines: [String])
    /// The input and output of any other tool.
    case raw(input: String, output: String)
}

/// DetailEntry is a line of a detail.
public struct DetailEntry: Equatable, Sendable {
    public let text: String
    public let symbol: Symbol?
    public let value: String?
    public let mono: Bool
}

/// ToolPresentation says how a tool row of the chat reads: its icon, subject and count, its
/// result, and what it opens.
public enum ToolPresentation {
    /// The lines a detail lists before "+ N autres".
    static let detailLimit = 3
    private static let images: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "svg"]

    /// Whether a read joins the reads before it in one row.
    static func mergesReads(_ previous: [Hubloo_V1_ToolCall], _ call: Hubloo_V1_ToolCall) -> Bool {
        call.name == "Read" && !isImage(call) && previous.allSatisfy { $0.name == "Read" && !isImage($0) }
    }

    /// The content of the row of an entry.
    public static func row(for entry: ToolEntry) -> ToolRowContent {
        guard let call = entry.calls.first else { return ToolRowContent(kind: .other, subject: "") }
        if entry.calls.count > 1 {
            let count = entry.calls.count
            return ToolRowContent(
                kind: .read,
                subject: entry.isRunning
                    ? String(localized: "Reading \(count) files", bundle: #bundle)
                    : String(localized: "\(count) files read", bundle: #bundle),
                result: result(entry.calls))
        }
        return row(for: call)
    }

    private static func row(for call: Hubloo_V1_ToolCall) -> ToolRowContent {
        let input = ToolInput(call.inputJson)
        switch call.name {
        case "Read":
            return ToolRowContent(
                kind: isImage(call) ? .image : .read, subject: fileName(path(of: call)), mono: true,
                result: result([call]))
        case "Grep", "Glob":
            let count = resultLines(call.output).count
            return ToolRowContent(
                kind: call.name == "Grep" ? .search : .files,
                subject: input.string("pattern") ?? "", count: count > 0 ? Format.count(count) : nil, mono: true,
                result: result([call]))
        case "Bash":
            let command = input.string("command") ?? ""
            return ToolRowContent(
                kind: .command, subject: firstLine(command), mono: true, result: commandResult(call))
        case "WebSearch":
            return ToolRowContent(
                kind: .webSearch, subject: input.string("query") ?? "", result: result([call]))
        case "WebFetch":
            let url = input.string("url") ?? ""
            return ToolRowContent(
                kind: .webFetch, subject: URL(string: url)?.host() ?? url, result: result([call]))
        case "Skill":
            return ToolRowContent(
                kind: .skill, verb: "Skill", subject: input.string(anyOf: ["skill", "command"]) ?? "",
                result: result([call]))
        default:
            let name = ToolName(call.name)
            return ToolRowContent(
                kind: name.server == nil ? .other : .mcp, subject: name.server ?? name.tool,
                count: name.server == nil ? nil : name.tool, result: commandResult(call))
        }
    }

    /// What the row of an entry opens.
    public static func detail(for entry: ToolEntry) -> ToolDetail {
        guard let call = entry.calls.first else { return .raw(input: "", output: "") }
        if entry.calls.count > 1 || call.name == "Read" {
            return .files(entry.calls.map { DetailEntry(file: path(of: $0), value: lineCount(of: $0)) })
        }
        let input = ToolInput(call.inputJson)
        switch call.name {
        case "Grep", "Glob":
            return limited(
                resultLines(call.output).map {
                    DetailEntry(text: $0, symbol: .document, value: nil, mono: true)
                })
        case "Bash":
            return .output(command: input.string("command"), lines: resultLines(call.output, keepBlank: true))
        case "WebSearch", "WebFetch":
            let lines = [input.string("url")].compactMap { $0 } + resultLines(call.output)
            return limited(lines.map { DetailEntry(text: $0, symbol: .globe, value: nil, mono: false) })
        default:
            return .raw(input: call.inputJson, output: call.output)
        }
    }

    private static func limited(_ entries: [DetailEntry]) -> ToolDetail {
        .lines(Array(entries.prefix(detailLimit)), more: max(entries.count - detailLimit, 0))
    }

    /// A command shows a check once it succeeds, a cross when it fails.
    private static func commandResult(_ call: Hubloo_V1_ToolCall) -> ToolResult? {
        switch call.status {
        case .running: .running
        case .succeeded: .succeeded
        case .failed, .refused: .failed
        case .unspecified, .UNRECOGNIZED: nil
        }
    }

    /// Reads and searches show nothing once they succeed: a spinner while one runs, a cross when one
    /// fails.
    private static func result(_ calls: [Hubloo_V1_ToolCall]) -> ToolResult? {
        if calls.contains(where: { $0.status == .failed || $0.status == .refused }) { return .failed }
        return calls.contains { $0.status == .running } ? .running : nil
    }

    static func path(of call: Hubloo_V1_ToolCall) -> String {
        call.filePath.isEmpty ? ToolInput(call.inputJson).string(anyOf: ["file_path", "path"]) ?? "" : call.filePath
    }

    private static func isImage(_ call: Hubloo_V1_ToolCall) -> Bool {
        images.contains(URL(fileURLWithPath: path(of: call)).pathExtension.lowercased())
    }

    private static func fileName(_ path: String) -> String {
        path.isEmpty ? "" : URL(fileURLWithPath: path).lastPathComponent
    }

    private static func lineCount(of call: Hubloo_V1_ToolCall) -> String? {
        let count = resultLines(call.output).count
        return count > 0 ? Format.lines(count) : nil
    }

    private static func firstLine(_ text: String) -> String {
        String(text.prefix { $0 != "\n" })
    }

    static func resultLines(_ output: String, keepBlank: Bool = false) -> [String] {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let kept = keepBlank ? lines : lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return kept.last?.isEmpty == true ? Array(kept.dropLast()) : kept
    }
}

extension DetailEntry {
    init(file path: String, value: String?) {
        self.init(text: path, symbol: .document, value: value, mono: true)
    }
}
