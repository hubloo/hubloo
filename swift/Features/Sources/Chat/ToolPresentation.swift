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
    /// The lines a long block of tools shows while folded.
    static let linesShownFolded = 3
    /// The fewest lines a block folds: four show whole, since folding one line behind the line that
    /// unfolds it gains nothing.
    static let fewestLinesToFold = 5
    private static let images: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "svg"]

    /// Whether a read joins the reads before it in one row.
    static func mergesReads(_ previous: [Hubloo_V1_ToolCall], _ call: Hubloo_V1_ToolCall) -> Bool {
        call.name == "Read" && !isImage(call) && previous.allSatisfy { $0.name == "Read" && !isImage($0) }
    }

    /// The time a command may run before the agent stops it, unless the call asks for another.
    static let commandTimeout: TimeInterval = 120
    /// The longest time a command may ask for: a longer one is cut to it.
    static let longestCommandTimeout: TimeInterval = 600

    /// The content of the row of an entry, with the clock of a call that runs.
    public static func row(for entry: ToolEntry) -> ToolRowContent {
        var content = plainRow(for: entry)
        if content.result == .running, let running = entry.runningSince {
            content.clock = RunningClock(start: running.start, limit: limit(of: running.call))
        }
        return content
    }

    private static func plainRow(for entry: ToolEntry) -> ToolRowContent {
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

    /// How long a call may run before the agent stops it: the timeout of a command, the one it
    /// asks for in milliseconds or two minutes. Nil for a command left in the background, which
    /// returns at once, and for the tools nothing stops.
    static func limit(of call: Hubloo_V1_ToolCall) -> TimeInterval? {
        guard call.name == "Bash" else { return nil }
        let input = ToolInput(call.inputJson)
        guard input.bool("run_in_background") != true else { return nil }
        guard let asked = input.number("timeout"), asked > 0 else { return commandTimeout }
        return min(asked / 1000, longestCommandTimeout)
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
                kind: .command, subject: firstLine(command), mono: true, result: result([call]))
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
                count: name.server == nil ? nil : name.tool, result: result([call]))
        }
    }

    /// The entries of a block whose lines show: all of them, unless the block is long enough to fold
    /// and folded, when its first ones alone show.
    static func shown(_ entries: [ToolEntry], unfolded: Bool) -> ArraySlice<ToolEntry> {
        entries.count < fewestLinesToFold || unfolded ? entries[...] : entries.prefix(linesShownFolded)
    }

    /// Whether a block shows every line before the reader chooses: when a line it would fold away is
    /// open, so a block growing past four lines, or a conversation opened again, never hides a detail
    /// the reader opened.
    static func unfoldsByDefault(_ entries: [ToolEntry], open: Set<String>) -> Bool {
        entries.count >= fewestLinesToFold && entries.dropFirst(linesShownFolded).contains { open.contains($0.id) }
    }

    /// The line that ends a block long enough to fold, nil for a shorter one. Folded, it says how
    /// many actions it hides and names the one of them still running, else shows a failure among
    /// them: a failure is what the reader must not miss, and the lines shown carry their own.
    static func fold(for entries: [ToolEntry], unfolded: Bool) -> ToolFold? {
        guard entries.count >= fewestLinesToFold else { return nil }
        if unfolded { return ToolFold(label: String(localized: "Show less", bundle: #bundle), isUnfolded: true) }
        let hidden = entries.dropFirst(linesShownFolded)
        let running = hidden.first(where: \.isRunning).map { row(for: $0) }
        let failed = hidden.contains { $0.calls.contains { $0.status == .failed || $0.status == .refused } }
        return ToolFold(
            label: String(localized: "\(hidden.count) more actions", bundle: #bundle), isUnfolded: false,
            subject: running.map { [$0.verb, $0.subject].compactMap { $0 }.joined(separator: " ") },
            mono: running?.mono ?? false,
            result: running != nil ? .running : failed ? .failed : nil)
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

    /// An action shows nothing once it succeeds, so a block of tools stays grey: a spinner while one
    /// of its calls runs, a cross when one fails.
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
