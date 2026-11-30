import Foundation

/// The family of a language, which decides how its lines are read.
enum LanguageFamily: Sendable {
    /// Code with comments, strings, keywords, calls and types.
    case code
    case json
    case yaml
    case diff
    case markdown
}

/// What the tokenizer recognizes in a language.
struct Grammar: Sendable {
    var family = LanguageFamily.code
    /// Whether the language is unknown: its code is left uncolored.
    var isPlain = false
    var lineComments: [String] = []
    var blockComment: (open: String, close: String)?
    var quotes: Set<Unicode.Scalar> = []
    /// The quotes whose strings run over several lines.
    var multilineQuotes: Set<Unicode.Scalar> = []
    /// Whether a tripled quote opens a string over several lines, as in Python.
    var tripleQuotes = false
    var keywords: Set<String> = []
    var ignoresCase = false
    var colorsTypes = false
    var colorsCalls = false

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    init(language: String?) {
        guard let name = language?.lowercased(), !name.isEmpty else {
            isPlain = true
            return
        }
        quotes = ["\"", "'"]
        switch Self.aliases[name] ?? name {
        case "swift":
            cLike(Keywords.swift)
            multilineQuotes = []
            tripleQuotes = true
        case "go":
            cLike(Keywords.golang)
            quotes.insert("`")
            multilineQuotes = ["`"]
        case "js":
            cLike(Keywords.javascript)
            quotes.insert("`")
            multilineQuotes = ["`"]
        case "rust":
            cLike(Keywords.rust)
        case "python":
            lineComments = ["#"]
            keywords = Keywords.python
            tripleQuotes = true
            colorsTypes = true
            colorsCalls = true
        case "shell":
            lineComments = ["#"]
            keywords = Keywords.shell
            quotes.insert("`")
        case "sql":
            lineComments = ["--"]
            blockComment = ("/*", "*/")
            keywords = Keywords.sql
            ignoresCase = true
            colorsCalls = true
        case "json":
            family = .json
            quotes = ["\""]
            keywords = ["true", "false", "null"]
        case "yaml":
            family = .yaml
            lineComments = ["#"]
            keywords = ["true", "false", "null", "yes", "no", "on", "off"]
        case "diff":
            family = .diff
        case "markdown":
            family = .markdown
        case "ruby", "toml", "make", "dockerfile", "r", "perl", "ini":
            lineComments = ["#"]
            keywords = Keywords.generic
        case "lua", "haskell":
            lineComments = ["--"]
            keywords = Keywords.generic
        default:
            if Self.cFamily.contains(name) { cLike(Keywords.generic) } else { isPlain = true }
        }
    }

    private mutating func cLike(_ words: Set<String>) {
        lineComments = ["//"]
        blockComment = ("/*", "*/")
        keywords = words
        colorsTypes = true
        colorsCalls = true
    }

    private static let aliases: [String: String] = [
        "golang": "go", "ts": "js", "tsx": "js", "typescript": "js", "jsx": "js", "javascript": "js", "mjs": "js",
        "cjs": "js", "py": "python", "python3": "python", "sh": "shell", "bash": "shell", "zsh": "shell",
        "console": "shell", "shellsession": "shell", "fish": "shell", "jsonc": "json", "json5": "json", "yml": "yaml",
        "postgres": "sql", "postgresql": "sql", "sqlite": "sql", "mysql": "sql", "patch": "diff", "md": "markdown",
        "rs": "rust", "rb": "ruby", "makefile": "make", "conf": "ini", "pl": "perl", "hs": "haskell",
    ]

    private static let cFamily: Set<String> = [
        "java", "kotlin", "kt", "c", "h", "cpp", "cc", "hpp", "cs", "csharp", "scala", "dart", "php", "objc", "m",
        "proto", "zig",
    ]
}

/// The keywords of the languages the highlighter knows.
enum Keywords {
    static let swift: Set<String> = [
        "actor", "any", "as", "associatedtype", "async", "await", "break", "case", "catch", "class", "continue",
        "default", "defer", "deinit", "do", "else", "enum", "extension", "fallthrough", "false", "fileprivate",
        "final", "for", "func", "guard", "if", "import", "in", "init", "inout", "internal", "is", "isolated", "lazy",
        "let", "mutating", "nil", "nonisolated", "open", "override", "private", "protocol", "public", "repeat",
        "rethrows", "return", "self", "Self", "some", "static", "struct", "subscript", "super", "switch", "throw",
        "throws", "true", "try", "typealias", "unowned", "var", "weak", "where", "while",
    ]
    static let golang: Set<String> = [
        "break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough", "false", "for",
        "func", "go", "goto", "if", "import", "interface", "iota", "map", "nil", "package", "range", "return",
        "select", "struct", "switch", "true", "type", "var",
    ]
    static let javascript: Set<String> = [
        "abstract", "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "declare",
        "default", "delete", "do", "else", "enum", "export", "extends", "false", "finally", "for", "from", "function",
        "if", "implements", "import", "in", "instanceof", "interface", "keyof", "let", "namespace", "new", "null",
        "of", "private", "protected", "public", "readonly", "return", "static", "super", "switch", "this", "throw",
        "true", "try", "type", "typeof", "undefined", "var", "void", "while", "yield",
    ]
    static let rust: Set<String> = [
        "as", "async", "await", "break", "const", "continue", "crate", "else", "enum", "extern", "false", "fn", "for",
        "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut", "pub", "ref", "return", "self", "Self",
        "static", "struct", "super", "trait", "true", "type", "unsafe", "use", "where", "while",
    ]
    static let python: Set<String> = [
        "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del", "elif", "else", "except",
        "False", "finally", "for", "from", "global", "if", "import", "in", "is", "lambda", "None", "nonlocal", "not",
        "or", "pass", "raise", "return", "self", "True", "try", "while", "with", "yield",
    ]
    static let shell: Set<String> = [
        "alias", "case", "cd", "do", "done", "echo", "elif", "else", "esac", "exit", "export", "fi", "for", "function",
        "if", "in", "local", "readonly", "return", "set", "shift", "source", "then", "unset", "until", "while",
    ]
    static let sql: Set<String> = [
        "add", "all", "alter", "and", "as", "asc", "begin", "between", "by", "case", "commit", "create", "default",
        "delete", "desc", "distinct", "drop", "else", "end", "exists", "foreign", "from", "group", "having", "if",
        "in", "index", "inner", "insert", "into", "is", "join", "key", "left", "like", "limit", "not", "null",
        "offset", "on", "or", "order", "outer", "primary", "references", "returning", "right", "rollback", "select",
        "set", "table", "then", "union", "unique", "update", "values", "when", "where", "with",
    ]
    static let generic: Set<String> = [
        "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "def", "default", "do",
        "else", "end", "enum", "export", "extends", "false", "final", "for", "fun", "function", "if", "implements",
        "import", "in", "interface", "is", "let", "module", "namespace", "new", "nil", "null", "package", "private",
        "protected", "public", "require", "return", "self", "static", "struct", "super", "switch", "this", "throw",
        "throws", "true", "try", "typedef", "using", "val", "var", "void", "when", "while",
    ]
}
