import SwiftUI

/// The kind of a piece of code, which the theme colors.
public enum SyntaxKind: Sendable, Hashable, CaseIterable {
    case keyword
    case string
    case number
    case comment
    case type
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

/// Colors code by its language with a light tokenizer: comments, strings, numbers, keywords and
/// type names. It never fails: an unknown language only gets its strings and numbers colored. It
/// is pure, and runs on any thread.
public enum SyntaxHighlighter {
    /// The colored runs of the code.
    public static func spans(in code: String, language: String?) -> [SyntaxSpan] {
        var tokenizer = Tokenizer(scalars: Array(code.unicodeScalars), grammar: Grammar(language: language))
        return tokenizer.spans()
    }
}

/// What the tokenizer recognizes in a language.
struct Grammar {
    var lineComments: [String] = []
    var blockComment: (open: String, close: String)?
    var quotes: Set<Unicode.Scalar> = ["\"", "'"]
    var keywords: Set<String> = []
    var colorsTypes = false

    private static let cLike: Set<String> = [
        "swift", "ts", "tsx", "typescript", "js", "jsx", "javascript", "go", "rust", "rs", "java", "kotlin", "kt",
        "c", "h", "cpp", "cc", "hpp", "cs", "csharp", "scala", "dart", "php", "objc", "m", "proto", "json",
    ]
    private static let hashComments: Set<String> = [
        "sh", "bash", "zsh", "shell", "console", "python", "py", "ruby", "rb", "yaml", "yml", "toml", "make",
        "makefile", "dockerfile", "r", "perl", "pl", "ini", "conf",
    ]
    private static let dashComments: Set<String> = ["sql", "lua", "haskell", "hs"]

    static let keywordList: Set<String> = [
        "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "default", "defer", "do",
        "else", "enum", "export", "extends", "extension", "false", "final", "for", "from", "func", "function", "go",
        "guard", "if", "impl", "implements", "import", "in", "interface", "is", "let", "match", "mut", "new", "nil",
        "null", "package", "private", "protocol", "pub", "public", "return", "self", "static", "struct", "super",
        "switch", "this", "throw", "throws", "true", "try", "type", "typeof", "undefined", "use", "var", "void",
        "where", "while", "yield", "def", "elif", "except", "lambda", "None", "True", "False", "pass", "raise",
        "with", "not", "and", "or", "fn", "chan", "map", "range", "select", "then", "fi", "esac", "done", "echo",
        "local", "readonly", "SELECT", "FROM", "WHERE", "INSERT", "UPDATE", "DELETE", "JOIN", "ON", "AND", "OR",
        "CREATE", "TABLE", "INTO", "VALUES", "end", "begin", "module", "require", "unless", "until", "elsif",
    ]

    init(language: String?) {
        guard let name = language?.lowercased(), !name.isEmpty else { return }
        keywords = Self.keywordList
        if Self.cLike.contains(name) {
            lineComments = ["//"]
            blockComment = ("/*", "*/")
            colorsTypes = true
            if ["ts", "tsx", "typescript", "js", "jsx", "javascript", "go"].contains(name) { quotes.insert("`") }
        } else if Self.hashComments.contains(name) {
            lineComments = ["#"]
            colorsTypes = name == "python" || name == "py" || name == "ruby" || name == "rb"
            if ["sh", "bash", "zsh", "shell", "console"].contains(name) { quotes.insert("`") }
        } else if Self.dashComments.contains(name) {
            lineComments = ["--"]
        }
    }
}

/// One pass over the scalars of the code.
struct Tokenizer {
    let scalars: [Unicode.Scalar]
    let grammar: Grammar
    private var position = 0
    private var result: [SyntaxSpan] = []

    init(scalars: [Unicode.Scalar], grammar: Grammar) {
        self.scalars = scalars
        self.grammar = grammar
    }

    mutating func spans() -> [SyntaxSpan] {
        while position < scalars.count {
            let start = position
            let scalar = scalars[position]
            if grammar.lineComments.contains(where: { matches($0) }) {
                skip { $0 != "\n" }
                emit(start, .comment)
            } else if let block = grammar.blockComment, matches(block.open) {
                position += block.open.unicodeScalars.count
                while position < scalars.count, !matches(block.close) { position += 1 }
                position = min(position + block.close.unicodeScalars.count, scalars.count)
                emit(start, .comment)
            } else if grammar.quotes.contains(scalar) {
                readString(closing: scalar)
                emit(start, .string)
            } else if scalar.properties.numericType != nil, !isIdentifier(before: start) {
                skip { $0.properties.isAlphabetic || $0.properties.numericType != nil || $0 == "_" || $0 == "." }
                emit(start, .number)
            } else if Self.isIdentifierStart(scalar) {
                skip { Self.isIdentifierStart($0) || $0.properties.numericType != nil }
                let word = String(String.UnicodeScalarView(scalars[start..<position]))
                if grammar.keywords.contains(word) {
                    emit(start, .keyword)
                } else if grammar.colorsTypes, let first = word.unicodeScalars.first, first.properties.isUppercase {
                    emit(start, .type)
                }
            } else {
                position += 1
            }
        }
        return result
    }

    private func matches(_ token: String) -> Bool {
        var index = position
        for scalar in token.unicodeScalars {
            guard index < scalars.count, scalars[index] == scalar else { return false }
            index += 1
        }
        return true
    }

    private mutating func skip(while condition: (Unicode.Scalar) -> Bool) {
        while position < scalars.count, condition(scalars[position]) { position += 1 }
    }

    /// Reads a string up to its closing quote, past the escaped ones; a string left open stops at
    /// the end of its line, so one stray quote never colors the rest of the code.
    private mutating func readString(closing: Unicode.Scalar) {
        position += 1
        while position < scalars.count {
            let scalar = scalars[position]
            if scalar == "\\" {
                position += 2
            } else if scalar == closing {
                position += 1
                return
            } else if scalar == "\n", closing != "`" {
                return
            } else {
                position += 1
            }
        }
        position = min(position, scalars.count)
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
