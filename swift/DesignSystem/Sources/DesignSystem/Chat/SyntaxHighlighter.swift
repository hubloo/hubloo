import OSLog
import SwiftUI

/// The kind of a piece of code, which the theme colors.
public enum SyntaxKind: Sendable, Hashable, CaseIterable {
    case keyword
    case string
    case number
    case comment
    case type
    /// A function called or declared.
    case function
    /// A key of JSON or YAML.
    case property
    /// An added line of a diff.
    case inserted
    /// A removed line of a diff.
    case deleted
    /// A header: the hunks and files of a diff, the headings of Markdown.
    case meta
}

/// A run of code of one kind, as offsets in the Unicode scalars of the code.
public struct SyntaxSpan: Sendable, Hashable {
    /// The scalars the run covers.
    public let range: Range<Int>
    /// Its kind.
    public let kind: SyntaxKind

    /// A run of the given scalars and kind.
    public init(range: Range<Int>, kind: SyntaxKind) {
        self.range = range
        self.kind = kind
    }

    func shifted(by offset: Int) -> SyntaxSpan {
        SyntaxSpan(range: (range.lowerBound + offset)..<(range.upperBound + offset), kind: kind)
    }
}

extension SyntaxSpan {
    /// The text as an attributed string, each run in the color the given function picks for its
    /// kind. The runs are walked once, in order; a run past the end of the text, which a folded block
    /// cuts, is cut with it.
    public static func attributed(
        _ text: String, spans: [SyntaxSpan], color: (SyntaxKind) -> Color
    ) -> AttributedString {
        var result = AttributedString(text)
        let scalars = result.unicodeScalars
        let count = text.unicodeScalars.count
        var index = scalars.startIndex
        var offset = 0
        for span in spans {
            let lower = span.range.lowerBound
            let upper = min(span.range.upperBound, count)
            guard lower >= offset, lower < upper else { continue }
            index = scalars.index(index, offsetBy: lower - offset)
            let end = scalars.index(index, offsetBy: upper - lower)
            result[index..<end].foregroundColor = color(span.kind)
            index = end
            offset = upper
        }
        return result
    }
}

/// Where a line of code starts: in plain code, inside a block comment, or inside a string that
/// runs over several lines.
public enum LineState: Sendable, Hashable {
    case code
    case comment
    case string(closing: Unicode.Scalar, triple: Bool)
}

/// Colors code by its language with a light tokenizer, line by line: a line is colored from the
/// state the line before left, so code that grows is colored again from its last line only. It
/// never fails: an unknown language gets nothing colored. It is pure, and runs on any thread.
public enum SyntaxHighlighter {
    /// Measures the coloring in Instruments and the performance tests.
    static let signposter = OSSignposter(subsystem: "com.hubloo.app", category: "rendering")

    /// The colored runs of the code.
    public static func spans(in code: String, language: String?) -> [SyntaxSpan] {
        CodeSnippet(code, language: language).spans
    }

    /// The runs of one line, relative to its start, and the state the next line starts in.
    static func colorLine(
        _ scalars: [Unicode.Scalar], from state: LineState, grammar: Grammar
    ) -> (spans: [SyntaxSpan], end: LineState) {
        var tokenizer = Tokenizer(scalars: scalars, grammar: grammar, state: state)
        return tokenizer.run()
    }
}

/// One pass over the scalars of a line.
struct Tokenizer {
    let scalars: [Unicode.Scalar]
    let grammar: Grammar
    private var state: LineState
    private var position = 0
    private var result: [SyntaxSpan] = []

    init(scalars: [Unicode.Scalar], grammar: Grammar, state: LineState) {
        self.scalars = scalars
        self.grammar = grammar
        self.state = state
    }

    mutating func run() -> (spans: [SyntaxSpan], end: LineState) {
        if grammar.isPlain { return ([], state) }
        switch grammar.family {
        case .diff: diffLine()
        case .markdown: markdownLine()
        case .yaml:
            yamlKey()
            code()
        case .code, .json: code()
        }
        return (result, state)
    }

    private mutating func code() {
        resume()
        while position < scalars.count {
            let start = position
            let scalar = scalars[position]
            if grammar.lineComments.contains(where: { matches($0) }) {
                position = scalars.count
                emit(start, .comment)
            } else if let block = grammar.blockComment, matches(block.open) {
                position += block.open.unicodeScalars.count
                state = .comment
                closeComment(from: start)
            } else if grammar.quotes.contains(scalar) {
                let triple = grammar.tripleQuotes && matches(String(repeating: String(scalar), count: 3))
                position += triple ? 3 : 1
                state = .string(closing: scalar, triple: triple)
                closeString(from: start)
            } else if scalar.properties.numericType != nil, !isIdentifier(before: start) {
                skip { $0.properties.isAlphabetic || $0.properties.numericType != nil || $0 == "_" || $0 == "." }
                emit(start, .number)
            } else if Self.isIdentifierStart(scalar) {
                skip { Self.isIdentifierStart($0) || $0.properties.numericType != nil }
                word(from: start)
            } else {
                position += 1
            }
        }
    }

    /// Colors a word: a keyword, a type name, or a call.
    private mutating func word(from start: Int) {
        let word = String(String.UnicodeScalarView(scalars[start..<position]))
        if grammar.keywords.contains(grammar.ignoresCase ? word.lowercased() : word) {
            emit(start, .keyword)
        } else if grammar.colorsTypes, let first = word.unicodeScalars.first, first.properties.isUppercase {
            emit(start, .type)
        } else if grammar.colorsCalls, position < scalars.count, scalars[position] == "(" {
            emit(start, .function)
        }
    }

    /// Carries on the comment or the string the line starts in.
    private mutating func resume() {
        switch state {
        case .code: return
        case .comment: closeComment(from: 0)
        case .string: closeString(from: 0)
        }
    }

    private mutating func closeComment(from start: Int) {
        guard let block = grammar.blockComment else {
            state = .code
            return
        }
        while position < scalars.count, !matches(block.close) { position += 1 }
        if position < scalars.count {
            position += block.close.unicodeScalars.count
            state = .code
        }
        emit(start, .comment)
    }

    /// Reads a string up to its closing quote, past the escaped ones. A string that cannot run over
    /// lines stops at the end of its line, so one stray quote never colors the rest of the code.
    private mutating func closeString(from start: Int) {
        guard case .string(let closing, let triple) = state else { return }
        let closer = triple ? String(repeating: String(closing), count: 3) : String(closing)
        while position < scalars.count {
            if scalars[position] == "\\" {
                position += 2
            } else if matches(closer) {
                position += closer.unicodeScalars.count
                state = .code
                break
            } else {
                position += 1
            }
        }
        position = min(position, scalars.count)
        if case .string = state, !triple, !grammar.multilineQuotes.contains(closing) { state = .code }
        emit(start, isKey(after: position) ? .property : .string)
    }

    /// Whether a string just read is the key of a JSON object.
    private func isKey(after index: Int) -> Bool {
        guard grammar.family == .json else { return false }
        var index = index
        while index < scalars.count, scalars[index] == " " { index += 1 }
        return index < scalars.count && scalars[index] == ":"
    }

    /// The key a line of YAML starts with, after its indent and an item dash.
    private mutating func yamlKey() {
        skip { $0 == " " }
        if matches("- ") { position += 2 }
        let start = position
        guard position < scalars.count, scalars[position] != "#" else { return }
        skip { $0 != ":" && $0 != " " && $0 != "\"" && $0 != "'" }
        let next = position + 1
        if position > start, position < scalars.count, scalars[position] == ":",
            next == scalars.count || scalars[next] == " "
        {
            emit(start, .property)
        } else {
            position = start
        }
    }

    private mutating func diffLine() {
        position = scalars.count
        if matches("+++", at: 0) || matches("---", at: 0) || matches("@@", at: 0) || matches("diff ", at: 0)
            || matches("index ", at: 0)
        {
            emit(0, .meta)
        } else if matches("+", at: 0) {
            emit(0, .inserted)
        } else if matches("-", at: 0) {
            emit(0, .deleted)
        }
    }

    private mutating func markdownLine() {
        if state == .code, matches("#", at: 0) {
            position = scalars.count
            emit(0, .meta)
            return
        }
        skip { $0 == " " }
        let start = position
        if matches("- ") || matches("* ") || matches("+ ") {
            position += 1
            emit(start, .keyword)
        }
        while position < scalars.count {
            let start = position
            if scalars[position] == "`" {
                position += 1
                skip { $0 != "`" }
                position = min(position + 1, scalars.count)
                emit(start, .string)
            } else {
                position += 1
            }
        }
    }

    private func matches(_ token: String, at start: Int? = nil) -> Bool {
        var index = start ?? position
        for scalar in token.unicodeScalars {
            guard index < scalars.count, scalars[index] == scalar else { return false }
            index += 1
        }
        return true
    }

    private mutating func skip(while condition: (Unicode.Scalar) -> Bool) {
        while position < scalars.count, condition(scalars[position]) { position += 1 }
    }

    private static func isIdentifierStart(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic || scalar == "_" || scalar == "$"
    }

    private func isIdentifier(before index: Int) -> Bool {
        index > 0 && Self.isIdentifierStart(scalars[index - 1])
    }

    private mutating func emit(_ start: Int, _ kind: SyntaxKind) {
        guard position > start else { return }
        result.append(SyntaxSpan(range: start..<position, kind: kind))
    }
}
