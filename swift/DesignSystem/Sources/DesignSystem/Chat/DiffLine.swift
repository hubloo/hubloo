/// A line of a unified diff, classified for display.
public struct DiffLine: Hashable, Sendable, Identifiable {
    /// What a line of a diff is.
    public enum Kind: Sendable, Hashable {
        /// The header of a hunk: "@@ -10,6 +10,51 @@".
        case hunk
        /// An added line.
        case addition
        /// A removed line.
        case removal
        /// An unchanged line around the changes.
        case context
    }

    /// The position of the line in the diff.
    public let id: Int
    /// What the line is.
    public let kind: Kind
    /// The text of the line, without its "+", "-" or " " sign.
    public let text: String
    /// The number of the line in the old file, for removed and unchanged lines.
    public let oldNumber: Int?
    /// The number of the line in the new file, for added and unchanged lines.
    public let newNumber: Int?

    /// A line of a diff.
    public init(id: Int, kind: Kind, text: String, oldNumber: Int? = nil, newNumber: Int? = nil) {
        self.id = id
        self.kind = kind
        self.text = text
        self.oldNumber = oldNumber
        self.newNumber = newNumber
    }

    /// The number shown in the gutter: the new one, or the old one for a removed line.
    public var number: Int? { newNumber ?? oldNumber }

    /// The lines of a unified diff. The headers of the file ("diff --git", "index", "---", "+++")
    /// and the "\ No newline at end of file" markers are left out; the numbers follow the hunks.
    public static func parse(_ unified: String) -> [DiffLine] {
        var parser = DiffParser()
        var raws = unified.split(separator: "\n", omittingEmptySubsequences: false)
        // The newline that ends the last line does not start another one.
        if raws.last?.isEmpty == true {
            raws.removeLast()
        }
        for raw in raws {
            parser.read(String(raw))
        }
        return parser.lines
    }
}

/// The added and removed lines of a diff.
public struct DiffCounts: Hashable, Sendable {
    /// The number of added lines.
    public let added: Int
    /// The number of removed lines.
    public let removed: Int

    /// The counts of the given lines.
    public init(_ lines: [DiffLine]) {
        added = lines.count { $0.kind == .addition }
        removed = lines.count { $0.kind == .removal }
    }
}

/// A file the agent created or changed, ready to draw: its diff is parsed and counted once, by
/// pure code the caller can run in the background and cache.
public struct FileDiff: Hashable, Sendable {
    /// The path of the file.
    public let path: String
    /// The grey word after the path: "nouveau".
    public let tag: String?
    /// The lines of the diff.
    public let lines: [DiffLine]
    /// The added and removed lines.
    public let counts: DiffCounts

    /// A file of already parsed lines.
    public init(path: String, lines: [DiffLine], tag: String? = nil) {
        self.path = path
        self.tag = tag
        self.lines = lines
        counts = DiffCounts(lines)
    }

    /// A file of the given unified diff, parsed here: build it off the main thread.
    public init(path: String, unified: String, tag: String? = nil) {
        self.init(path: path, lines: DiffLine.parse(unified), tag: tag)
    }
}

/// Reads a unified diff line by line. A hunk ends when the counts of its header are used up, so
/// the headers of the next file are not mistaken for removed or added lines.
private struct DiffParser {
    private(set) var lines: [DiffLine] = []
    private var oldLine: Int?
    private var newLine: Int?
    private var oldRemaining = 0
    private var newRemaining = 0

    private var inHunk: Bool { oldRemaining > 0 || newRemaining > 0 }

    mutating func read(_ raw: String) {
        if raw.hasPrefix("diff --git ") {
            oldRemaining = 0
            newRemaining = 0
        } else if raw.hasPrefix("@@") {
            readHunkHeader(raw)
        } else if raw.hasPrefix("\\") || (!inHunk && isFileHeader(raw)) {
            return
        } else if raw.hasPrefix("+") {
            newRemaining -= 1
            append(.addition, String(raw.dropFirst()), old: nil, new: next(&newLine))
        } else if raw.hasPrefix("-") {
            oldRemaining -= 1
            append(.removal, String(raw.dropFirst()), old: next(&oldLine), new: nil)
        } else {
            oldRemaining -= 1
            newRemaining -= 1
            let text = raw.hasPrefix(" ") ? String(raw.dropFirst()) : raw
            append(.context, text, old: next(&oldLine), new: next(&newLine))
        }
    }

    private func isFileHeader(_ raw: String) -> Bool {
        let headers = [
            "index ", "--- ", "+++ ", "new file mode", "deleted file mode", "similarity index", "rename from",
            "rename to", "old mode", "new mode",
        ]
        return headers.contains { raw.hasPrefix($0) }
    }

    private mutating func readHunkHeader(_ raw: String) {
        // "@@ -10,6 +10,51 @@ context": the start and the length of each range, after its sign.
        let ranges = raw.split(separator: " ").dropFirst().prefix(2)
        let old = ranges.first { $0.hasPrefix("-") }.map(Self.range)
        let new = ranges.first { $0.hasPrefix("+") }.map(Self.range)
        oldLine = old?.start
        newLine = new?.start
        oldRemaining = old?.count ?? 0
        newRemaining = new?.count ?? 0
        append(.hunk, raw, old: nil, new: nil)
    }

    /// The start and the length of a range: "10,6" is 6 lines from line 10, "10" a single line.
    private static func range(_ text: Substring) -> (start: Int?, count: Int) {
        let parts = text.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
        return (parts.first.flatMap { Int($0) }, parts.count > 1 ? Int(parts[1]) ?? 0 : 1)
    }

    private func next(_ counter: inout Int?) -> Int? {
        defer { counter = counter.map { $0 + 1 } }
        return counter
    }

    private mutating func append(_ kind: DiffLine.Kind, _ text: String, old: Int?, new: Int?) {
        lines.append(DiffLine(id: lines.count, kind: kind, text: text, oldNumber: old, newNumber: new))
    }
}
