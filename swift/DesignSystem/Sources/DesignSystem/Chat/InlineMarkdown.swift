import Foundation

/// The inline Markdown of the conversation: emphasis, strikethrough, inline code and links, bare
/// web addresses included. Parsing is pure and isolated from the main actor, so the caller can run
/// it in the background and cache the result.
public enum InlineMarkdown {
    /// The attributed text of the given Markdown; a text that is not valid Markdown is kept as
    /// written.
    public static func parse(_ markdown: String) -> AttributedString {
        parse(markdown, isComplete: true)
    }

    /// The attributed text of the given Markdown. A text still being written is read as it will
    /// most likely end: an open emphasis, code span or link is closed, and a mark with nothing after
    /// it yet is left out, so the text never shows a mark it will hide a moment later.
    public static func parse(_ markdown: String, isComplete: Bool) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let source = prepared(markdown, isComplete: isComplete)
        guard var parsed = try? AttributedString(markdown: source, options: options) else {
            return AttributedString(markdown)
        }
        for run in parsed.runs {
            if let link = run.link, !isSafe(link) { parsed[run.range].link = nil }
        }
        return parsed
    }

    /// Whether a link of the text of the agent may be opened: a web page or an address to write
    /// to, never a file, a shell or another app, which the text of an agent could otherwise reach.
    static func isSafe(_ link: URL) -> Bool {
        switch link.scheme?.lowercased() {
        case "http", "https": link.host?.isEmpty == false
        case "mailto": true
        default: false
        }
    }

    /// The text handed to the parser: bare web addresses in angle brackets, and the marks of a text
    /// being written closed.
    static func prepared(_ text: String, isComplete: Bool) -> String {
        guard !text.isEmpty else { return text }
        var scanner = InlineScanner(Array(text))
        scanner.run()
        if !isComplete { scanner.anticipate() }
        return String(scanner.output)
    }
}

/// One pass over the characters of an inline text, keeping the marks still open.
private struct InlineScanner {
    private struct Mark {
        let character: Character
        let count: Int
        /// Where the mark starts in the output.
        let start: Int
    }

    private let input: [Character]
    private(set) var output: [Character] = []
    private var position = 0
    private var marks: [Mark] = []
    private var code: Mark?
    private var isInLinkTarget = false
    /// How many brackets are open: the text of a link, where a bare address is only text.
    private var openBrackets = 0
    /// Where the run of marks ending the text starts in the output, when it closes nothing.
    private var danglingRun: Int?

    init(_ input: [Character]) {
        self.input = input
        output.reserveCapacity(input.count)
    }

    mutating func run() {
        while position < input.count {
            let character = input[position]
            if character == "\\", position + 1 < input.count {
                output += input[position...(position + 1)]
                position += 2
            } else if character == "`" {
                backticks()
            } else if code != nil {
                output.append(character)
                position += 1
            } else if character == "*" || character == "_" || character == "~" {
                emphasis(character)
            } else if character == "[" {
                openBrackets += 1
                output.append(character)
                position += 1
            } else if character == "]" {
                openBrackets = max(openBrackets - 1, 0)
                if position + 1 < input.count, input[position + 1] == "(" {
                    isInLinkTarget = true
                    output += ["]", "("]
                    position += 2
                } else {
                    output.append(character)
                    position += 1
                }
            } else if character == ")", isInLinkTarget {
                isInLinkTarget = false
                output.append(character)
                position += 1
            } else if character == "h", !isInLinkTarget, openBrackets == 0, let length = webAddress() {
                output.append("<")
                output += input[position..<(position + length)]
                output.append(">")
                position += length
            } else {
                output.append(character)
                position += 1
            }
        }
    }

    /// Closes what the text left open, as its end will most likely close it.
    mutating func anticipate() {
        // A bracket just opened may start a link, whose brackets hide: it shows with its text.
        if code == nil, output.last == "[", output.dropLast().last != "\\" {
            output.removeLast()
            openBrackets = max(openBrackets - 1, 0)
        }
        if let run = danglingRun {
            output.removeSubrange(run...)
            marks.removeAll { $0.start >= run }
        }
        if let open = code {
            if isBlank(after: open) {
                output.removeSubrange(open.start...)
                marks.removeAll { $0.start >= open.start }
            } else {
                output += Array(repeating: "`", count: open.count)
            }
        }
        if isInLinkTarget, code == nil { output.append(")") }
        for mark in marks.reversed() {
            if isBlank(after: mark) {
                output.removeSubrange(mark.start...)
            } else {
                while output.last?.isWhitespace == true { output.removeLast() }
                output += Array(repeating: mark.character, count: mark.count)
            }
        }
    }

    private mutating func backticks() {
        let count = runLength(of: "`")
        if let open = code {
            if open.count == count { code = nil }
        } else {
            code = Mark(character: "`", count: count, start: output.count)
        }
        output += Array(repeating: "`", count: count)
        position += count
    }

    /// Reads a run of emphasis marks, opening or closing a mark as CommonMark does for flanking
    /// runs; an underscore inside a word is a letter.
    private mutating func emphasis(_ character: Character) {
        let count = runLength(of: character)
        let before = position > 0 ? input[position - 1] : nil
        let after = position + count < input.count ? input[position + count] : nil
        let leftFlanking = after.map { !$0.isWhitespace } ?? false
        let rightFlanking = before.map { !$0.isWhitespace } ?? false
        let isWordy = { (neighbour: Character?) in neighbour.map { $0.isLetter || $0.isNumber } ?? false }
        let canOpen = character == "_" ? leftFlanking && !isWordy(before) : leftFlanking
        let canClose = character == "_" ? rightFlanking && !isWordy(after) : rightFlanking
        let start = output.count
        if canClose, let top = marks.last, top.character == character, top.count == count {
            marks.removeLast()
        } else if canOpen, character != "~" || count == 2 {
            marks.append(Mark(character: character, count: count, start: start))
        } else if after == nil {
            danglingRun = start
        }
        output += Array(repeating: character, count: count)
        position += count
    }

    /// The length of the bare web address at the position, if one starts there.
    private func webAddress() -> Int? {
        let rest = input[position...]
        guard rest.starts(with: "https://") || rest.starts(with: "http://") else { return nil }
        if let before = position > 0 ? input[position - 1] : nil,
            before.isLetter || before.isNumber || "<([/".contains(before)
        {
            return nil
        }
        var end = position
        while end < input.count, !input[end].isWhitespace, input[end] != "<", input[end] != "]" { end += 1 }
        while end > position, ".,:;!?\"')*_~".contains(input[end - 1]) {
            if input[end - 1] == ")", input[position..<end].contains("(") { break }
            end -= 1
        }
        let length = end - position
        return length > (rest.starts(with: "https://") ? 8 : 7) ? length : nil
    }

    private func runLength(of character: Character) -> Int {
        var end = position
        while end < input.count, input[end] == character { end += 1 }
        return end - position
    }

    private func isBlank(after mark: Mark) -> Bool {
        output[(mark.start + mark.count)...].allSatisfy(\.isWhitespace)
    }
}
