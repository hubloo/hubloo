import SwiftUI

#if canImport(AppKit)
    import AppKit
#else
    import UIKit
#endif

/// A block of code ready to draw: its lines are counted, its folded part cut and its runs colored
/// once, by pure code the caller can run in the background and cache.
public struct CodeSnippet: Hashable, Sendable {
    /// The lines a folded block shows.
    public static let visibleLineCount = 6

    /// The whole code.
    public let code: String
    /// Its language, written above it.
    public let language: String?
    /// Its number of lines.
    public let lineCount: Int
    /// The first lines, all a folded block lays out; the next one is cut by the fade.
    public let foldedCode: String
    /// The colored runs of the code, by its language.
    public let spans: [SyntaxSpan]
    /// Where the last line starts, in scalars and in bytes, the state it starts in and the runs
    /// before it: what a longer version of the code keeps rather than reads and colors again.
    private let tailOffset: Int
    private let tailByteOffset: Int
    private let tailState: LineState
    private let tailSpanCount: Int

    /// The snippet of the given code: build it off the main thread.
    public init(_ code: String, language: String? = nil) {
        self.init(code, language: language, extending: nil)
    }

    /// The snippet of the given code, reusing the colors of a shorter version of it: code being
    /// written is colored again from its last line only.
    public init(_ code: String, language: String?, extending previous: CodeSnippet?) {
        self.code = code
        self.language = language
        foldedCode = code.split(separator: "\n", maxSplits: Self.visibleLineCount + 1, omittingEmptySubsequences: false)
            .prefix(Self.visibleLineCount + 1).joined(separator: "\n")

        let signpost = SyntaxHighlighter.signposter.beginInterval("Highlight", "\(code.utf8.count) bytes")
        defer { SyntaxHighlighter.signposter.endInterval("Highlight", signpost) }
        let grammar = Grammar(language: language)
        var spans: [SyntaxSpan] = []
        var state = LineState.code
        // Where the line read starts, in scalars and in bytes, and its number.
        var start = 0
        var byteStart = 0
        var line = 0
        if let previous, previous.language == language,
            Self.starts(code, with: previous.code, count: previous.tailByteOffset)
        {
            spans = Array(previous.spans.prefix(previous.tailSpanCount))
            state = previous.tailState
            start = previous.tailOffset
            byteStart = previous.tailByteOffset
            line = previous.lineCount - 1
        }
        // Only the code from the last line of the previous version on is read.
        let scalars = Array(code.unicodeScalars[code.utf8.index(code.startIndex, offsetBy: byteStart)...])
        var tail = (offset: start, byteOffset: byteStart, state: state, spanCount: spans.count)
        var index = 0
        while true {
            let end = scalars[index...].firstIndex(of: "\n") ?? scalars.count
            tail = (start, byteStart, state, spans.count)
            let colored = SyntaxHighlighter.colorLine(Array(scalars[index..<end]), from: state, grammar: grammar)
            spans += colored.spans.map { $0.shifted(by: start) }
            state = colored.end
            guard end < scalars.count else { break }
            byteStart += scalars[index...end].reduce(0) { $0 + UTF8.width($1) }
            start += end + 1 - index
            index = end + 1
            line += 1
        }
        lineCount = line + 1
        self.spans = spans
        tailOffset = tail.offset
        tailByteOffset = tail.byteOffset
        tailState = tail.state
        tailSpanCount = tail.spanCount
    }

    /// Whether the first count bytes of code are those of prefix, compared as memory.
    private static func starts(_ code: String, with prefix: String, count: Int) -> Bool {
        var code = code
        var prefix = prefix
        return code.withUTF8 { code in
            prefix.withUTF8 { prefix in
                guard count <= code.count, count <= prefix.count else { return false }
                guard count > 0, let left = code.baseAddress, let right = prefix.baseAddress else { return true }
                return memcmp(left, right, count) == 0
            }
        }
    }

    /// Whether the block is cut until it is unfolded.
    public var isFoldable: Bool { lineCount > Self.visibleLineCount }
}

/// A block of code in the conversation: its language and "Copier" on top, the code in a well, its
/// long lines scrolling sideways. A long block lays out only its first lines, under a fade, with
/// "Afficher les N lignes" under a grey chevron, which unfolds it at once.
public struct CodeBlock: View {
    let snippet: CodeSnippet
    @State private var isExpanded = false
    @State private var copies = 0
    @State private var isCopied = false
    @Environment(\.theme) private var theme
    @Environment(\.readingSize) private var readingSize

    /// The block of an already prepared snippet.
    public init(_ snippet: CodeSnippet) {
        self.snippet = snippet
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            VStack(alignment: .leading, spacing: 0) {
                ScrollView(.horizontal) {
                    code
                        // Long lines scroll rather than wrap. A folded block is laid out at its full
                        // height then clipped, so the fade covers whole lines rather than a last line
                        // cut with an ellipsis.
                        .fixedSize()
                        .frame(maxHeight: isFolded ? Size.foldedCode : nil, alignment: .top)
                        .clipped()
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) {
                    if isFolded {
                        LinearGradient(
                            colors: [theme.surfaceWell.opacity(0), theme.surfaceWell], startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: Size.fade)
                        .allowsHitTesting(false)
                    }
                }
                if snippet.isFoldable {
                    // The whole block shows at once: nothing slides open.
                    FoldFooter(
                        title: ContentFold.title(lineCount: snippet.lineCount, isExpanded: isExpanded),
                        isExpanded: isExpanded
                    ) { isExpanded.toggle() }
                    .padding(.top, Spacing.xxxs)
                }
            }
            .padding(.vertical, Spacing.s)
            .padding(.horizontal, Spacing.m)
            .surface(.well)
        }
        .padding(Spacing.inset)
        .surface(.group)
        // A new copy restarts the wait, and leaving the screen cancels it.
        .task(id: copies) {
            guard copies > 0 else { return }
            isCopied = true
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled {
                withAnimation(Motion.quick) { isCopied = false }
            }
        }
    }

    /// The code, colored; on the Mac it selects with the texts around the block, as one document.
    @ViewBuilder private var code: some View {
        let colored = SyntaxSpan.attributed(isFolded ? snippet.foldedCode : snippet.code, spans: snippet.spans) {
            theme.syntaxColor($0)
        }
        #if os(macOS)
            SelectableText(
                content: ReadingText.attributed(
                    colored,
                    style: ReadingText.Style(
                        role: .code, readingSize: readingSize, weight: nil, color: NSColor(theme.textPrimary),
                        linkColor: NSColor(theme.accentText))),
                wraps: false, selectionColor: .selectedTextBackgroundColor, codeFill: .clear)
        #else
            Text(colored)
                .readingStyle(.code)
                .lineSpacing(Spacing.xxxs)
                .textSelection(.enabled)
        #endif
    }

    private var header: some View {
        HStack {
            if let language = snippet.language {
                Text(language).textStyle(.mono, tone: .secondary)
            }
            Spacer()
            Button(action: copy) {
                Text(isCopied ? "Copié" : "Copier")
                    .textStyle(.subtitle)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, Spacing.xxs)
    }

    private var isFolded: Bool {
        !isExpanded && snippet.isFoldable
    }

    private func copy() {
        #if canImport(AppKit)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(snippet.code, forType: .string)
        #else
            UIPasteboard.general.string = snippet.code
        #endif
        copies += 1
    }
}

/// ContentFold writes the grey line under a long content of the chat cut to its first lines: a
/// block of code, a diff.
enum ContentFold {
    /// "Afficher les N lignes" while the content is cut, "Réduire" once it shows whole.
    static func title(lineCount: Int, isExpanded: Bool) -> String {
        isExpanded ? "Réduire" : "Afficher les \(Format.lines(lineCount))"
    }
}

private let previewCode = CodeSnippet(
    """
    export const limiter = rateLimit({
      windowMs: 60_000,
      max: 5,
      standardHeaders: true,
      legacyHeaders: false,
      handler: (req, res) => res.status(429).json({ error: "Too many requests" }),
    })

    router.post("/login", limiter, login)
    """, language: "ts")

#Preview("Light") {
    VStack(spacing: Spacing.m) {
        CodeBlock(previewCode)
        CodeBlock(CodeSnippet("make test", language: "sh"))
    }
    .previewSurface(.light, width: Size.chat)
}

#Preview("Dark") {
    VStack(spacing: Spacing.m) {
        CodeBlock(previewCode)
        CodeBlock(CodeSnippet("make test", language: "sh"))
    }
    .previewSurface(.dark, width: Size.chat)
}
