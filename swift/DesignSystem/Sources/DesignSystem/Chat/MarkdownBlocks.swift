import Foundation

/// A block of a message of the agent, its inline Markdown parsed and its code colored.
public enum MarkdownBlock: Sendable, Equatable {
    case paragraph(AttributedString)
    /// A heading, its level from 1, the largest, to 6.
    case heading(level: Int, text: AttributedString)
    case code(CodeSnippet)
    case quote([MarkdownBlock])
    case list(MarkdownList)
    case table(MarkdownTable)
    /// A horizontal rule.
    case rule
}

/// A list, numbered or with bullets.
public struct MarkdownList: Sendable, Equatable {
    /// The number of the first item of a numbered list, nil for bullets.
    public let start: Int?
    public let items: [MarkdownListItem]

    public init(start: Int?, items: [MarkdownListItem]) {
        self.start = start
        self.items = items
    }
}

/// An item of a list: its blocks, and its box when it is a task.
public struct MarkdownListItem: Sendable, Equatable {
    /// Whether the box of a task is ticked; nil for an item that is not a task.
    public let isChecked: Bool?
    public let blocks: [MarkdownBlock]

    public init(isChecked: Bool?, blocks: [MarkdownBlock]) {
        self.isChecked = isChecked
        self.blocks = blocks
    }
}

/// How the cells of a column of a table are aligned.
public enum MarkdownAlignment: Sendable, Equatable {
    case leading
    case center
    case trailing
}

/// A table: its header, and its rows, each with one cell per column.
public struct MarkdownTable: Sendable, Equatable {
    /// The alignment of each column, which sets their number.
    public let alignments: [MarkdownAlignment]
    public let header: [AttributedString]
    public let rows: [[AttributedString]]

    public init(alignments: [MarkdownAlignment], header: [AttributedString], rows: [[AttributedString]]) {
        self.alignments = alignments
        self.header = header
        self.rows = rows
    }
}

/// What the render of a text being written keeps for the next one: the inline texts it parsed and
/// the code it colored. The next render, of the same text a few words longer, parses again only
/// what changed: its last line, and the code of its last line.
public struct MarkdownMemo: Sendable {
    var inline: [InlineKey: AttributedString] = [:]
    var code: [CodeSnippet] = []

    public init() {}
}

struct InlineKey: Hashable, Sendable {
    let text: String
    let isComplete: Bool
}

/// BlockSource is the text a block was parsed from, and whether it was parsed as still being
/// written. Two blocks of the same source are drawn the same, and comparing their sources costs a
/// comparison of bytes, or of pointers when both come from the same render, rather than of their
/// attributed strings: a view of a message compares its blocks at every update.
struct BlockSource: Hashable, Sendable {
    let text: Substring
    let isOpen: Bool
}

/// A message of the agent cut into its blocks. It is computed once, away from the main thread
/// when large, and the view only lays it out.
public struct RenderedMarkdown: Sendable, Equatable {
    /// The blocks, in order.
    public let blocks: [MarkdownBlock]
    /// The source of each block, nil for a block given whole rather than parsed.
    let sources: [BlockSource?]

    /// A message of the given blocks.
    public init(blocks: [MarkdownBlock]) {
        self.blocks = blocks
        sources = Array(repeating: nil, count: blocks.count)
    }

    /// A message of the blocks of the given messages, one after the other, each keeping its
    /// source.
    public init(joining parts: [RenderedMarkdown]) {
        blocks = parts.flatMap(\.blocks)
        sources = parts.flatMap(\.sources)
    }

    init(blocks: [MarkdownBlock], sources: [BlockSource?]) {
        self.blocks = blocks
        self.sources = sources
    }

    /// Two messages are equal when their blocks are, wherever they were parsed from.
    public static func == (lhs: RenderedMarkdown, rhs: RenderedMarkdown) -> Bool {
        lhs.blocks == rhs.blocks
    }

    /// The blocks of the given Markdown, read as GitHub does.
    ///
    /// A text still being written is read as it will most likely end, so its blocks keep their kind
    /// and their place as it grows: an open fence is a block of code, a first line of cells is a
    /// table before its delimiter row arrives, a lone marker is a list item, and an open emphasis
    /// is closed.
    public static func render(_ markdown: String, isComplete: Bool = true) -> RenderedMarkdown {
        var memo = MarkdownMemo()
        return render(markdown, isComplete: isComplete, memo: &memo)
    }

    /// The blocks of the given Markdown, reusing what the render of a shorter version of the text
    /// left in the memo, and leaving in it what this render parsed.
    public static func render(_ markdown: String, isComplete: Bool, memo: inout MarkdownMemo) -> RenderedMarkdown {
        var parser = MarkdownParser(isComplete: isComplete, memo: memo)
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.last == "\r" ? line.dropLast() : line
        }
        let rendered = parser.sourcedBlocks(lines)
        memo = parser.used
        return rendered
    }
}
