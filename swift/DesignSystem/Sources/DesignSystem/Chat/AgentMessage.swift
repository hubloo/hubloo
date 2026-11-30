import SwiftUI

/// A block of a message of the agent: running text, or a fenced block of code.
public enum MarkdownBlock: Sendable, Equatable {
    /// Text with its inline Markdown parsed.
    case text(AttributedString)
    /// A block of code, its lines counted and its runs colored.
    case code(CodeSnippet)
}

/// A message of the agent cut into its blocks, its Markdown parsed and its code colored. It is
/// computed once, away from the main thread, and the view only lays it out.
public struct RenderedMarkdown: Sendable, Equatable {
    /// The blocks, in order.
    public let blocks: [MarkdownBlock]

    /// A message of the given blocks.
    public init(blocks: [MarkdownBlock]) {
        self.blocks = blocks
    }

    /// The blocks of the given Markdown. Headings read as bold lines and bullets as dots; a fence
    /// still open, while the text streams, holds the code written so far, left plain until the
    /// text is complete.
    public static func render(_ markdown: String, isComplete: Bool = true) -> RenderedMarkdown {
        var blocks: [MarkdownBlock] = []
        var prose: [Substring] = []
        var code: [Substring] = []
        var language: String?
        var inFence = false

        func flushProse() {
            let text = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !text.isEmpty { blocks.append(.text(InlineMarkdown.parse(text))) }
            prose = []
        }
        func flushCode(colored: Bool = true) {
            let text = code.joined(separator: "\n")
            blocks.append(.code(CodeSnippet(text, language: language, colored: colored)))
            code = []
        }

        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop { $0 == " " }
            if trimmed.hasPrefix("```") {
                if inFence {
                    flushCode()
                } else {
                    flushProse()
                    let name = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    language = name.isEmpty ? nil : name
                }
                inFence.toggle()
            } else if inFence {
                code.append(line)
            } else {
                prose.append(Self.prose(line))
            }
        }
        if inFence { flushCode(colored: isComplete) } else { flushProse() }
        return RenderedMarkdown(blocks: blocks)
    }

    /// A line of prose with its heading marks turned bold and its bullet turned into a dot.
    private static func prose(_ line: Substring) -> Substring {
        let hashes = line.prefix { $0 == "#" }
        if (1...6).contains(hashes.count), line.dropFirst(hashes.count).first == " " {
            let title = line.dropFirst(hashes.count + 1).trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? "" : "**\(title)**"
        }
        let indent = line.prefix { $0 == " " }
        let rest = line.dropFirst(indent.count)
        if rest.hasPrefix("- ") || rest.hasPrefix("* ") {
            return "\(indent)• \(rest.dropFirst(2))"
        }
        return line
    }
}

/// A message of the agent laid out from its rendered blocks: its text, and its code in blocks.
public struct AgentMessage: View {
    let rendered: RenderedMarkdown
    let tone: TextTone

    /// The message of the given rendered blocks.
    public init(_ rendered: RenderedMarkdown, tone: TextTone = .primary) {
        self.rendered = rendered
        self.tone = tone
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            ForEach(Array(rendered.blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let text): AgentText(text, tone: tone)
                case .code(let code): CodeBlock(code)
                }
            }
        }
    }
}

private let previewMarkdown = """
    ## Résumé
    Le middleware `requireAuth` protège **toutes** les routes :
    - les 12 tests passent
    - la PR #142 est ouverte

    ```ts
    // Five tries a minute.
    export const limiter = rateLimit({ windowMs: 60_000, max: 5 })
    ```
    """

#Preview("Light") {
    AgentMessage(.render(previewMarkdown)).previewSurface(.light, width: Size.chat)
}

#Preview("Dark") {
    AgentMessage(.render(previewMarkdown)).previewSurface(.dark, width: Size.chat)
}
