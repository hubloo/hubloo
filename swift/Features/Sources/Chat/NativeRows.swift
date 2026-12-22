import AppKit
import DesignSystem
import Kit

/// RowState is what a row of the conversation draws beyond its content: what the reader opened in
/// it, the live text it follows, and the heights of the views of its own it holds.
struct RowState: Hashable, Sendable {
    /// The text streamed into the row since its item.
    var live = ""
    /// Whether the agent is still writing the row.
    var isStreaming = false
    /// The tool lines open, by the id of their entry, and the height of each open detail.
    var openTools: [String: CGFloat] = [:]
    /// Whether a long block of tool lines shows every line.
    var toolsUnfolded = false
    /// Whether the diff of a file card shows, nil for its default: open for a short diff.
    var fileExpanded: Bool?
    /// Whether the diff of a file card shows all its lines.
    var fileAllLines = false
    /// The blocks of code unfolded, and those just copied.
    var unfoldedCode: Set<Int> = []
    var copiedCode: Set<Int> = []
    /// The same, by the key of each text of a row that holds several: a card of a message between
    /// agents, the prompts of sub-agents.
    var unfoldedByKey: [String: Set<Int>] = [:]
    var copiedByKey: [String: Set<Int>] = [:]
    /// Whether a pasted message shows whole.
    var pastedExpanded = false
    /// The session of the sender of a message, which its name opens; nil while the app holds none.
    var senderSessionID: String?
    /// The height of a row drawn by SwiftUI: a queued message.
    var hostedHeight: CGFloat = 0
    /// The texts streaming into items not received yet, by item.
    var streaming: [StreamingText] = []
    /// What the reader did with a card, and what its element works with: the row is laid out again
    /// when either changes, as when an asset of the card arrives.
    var card = CardRowState()
    var cardContext = CardContext()
}

/// StreamingText is a text streaming into an item not received yet.
struct StreamingText: Hashable, Sendable {
    let id: String
    let text: String
}

/// RowContext is what every row is laid out with: the width, the reading size, the zoom, how far the
/// bubbles of the user run, and how its Markdown renders, which a row laid out on the main thread takes from the render cache.
struct RowContext: Sendable {
    var width: CGFloat
    let readingSize: ReadingSize
    /// The zoom the tokens of the layout read, whatever the zoom of the app meanwhile: a row laid out
    /// in the background as the zoom changes is laid out whole at the zoom it was asked at.
    let zoom: Zoom
    /// How far across the conversation the messages of the user may run.
    let bubbleSpan: BubbleSpan
    /// The Markdown of a text by its id, or nil while a long one renders, which shows the plain
    /// text.
    let markdown: @Sendable (_ text: String, _ id: String, _ isStreaming: Bool) -> RenderedMarkdown?
    /// What the text being written keeps of the blocks a token did not change.
    var memo: MarkdownMemoLayout?

    /// The context of a layout away from the main thread, which renders the Markdown on the spot.
    static func background(
        width: CGFloat, readingSize: ReadingSize, zoom: Zoom, bubbleSpan: BubbleSpan = .share
    ) -> RowContext {
        RowContext(
            width: width, readingSize: readingSize, zoom: zoom, bubbleSpan: bubbleSpan, markdown: NativeRows.render)
    }

    /// The same context at another width, keeping no memo.
    func inner(width: CGFloat) -> RowContext {
        var inner = self
        inner.width = width
        inner.memo = nil
        return inner
    }
}

/// NativeRows lays out each kind of row of the conversation with the layouts of the design system,
/// on any thread: a row never lays out while the conversation scrolls.
enum NativeRows {
    /// The slot of a row drawn whole by SwiftUI.
    static let hostedSlot = "hosted"

    /// The row laid out in its state, at the zoom of the context.
    static func layout(_ row: TranscriptRow, state: RowState, in context: RowContext) -> RowLayout {
        Zoom.with(context.zoom) { layoutAtZoom(row, state: state, in: context) }
    }

    // One case per kind of row: the switch grows with them, and stays exhaustive.
    // swiftlint:disable:next cyclomatic_complexity
    private static func layoutAtZoom(_ row: TranscriptRow, state: RowState, in context: RowContext) -> RowLayout {
        let width = context.width
        switch row {
        case .user(let user):
            return userMessage(user, state: state, in: context)
        case .agentText(let id, let text, _):
            return message(text + state.live, id: id, state: state, in: context)
        case .plan(let id, let text, _):
            var inner = context
            inner.width = ConversationLayouts.planBodyWidth(width)
            return ConversationLayouts.plan(message(text + state.live, id: id, state: state, in: inner), width: width)
        case .tools(_, let entries):
            return tools(entries, state: state, width: width)
        case .file(_, let call):
            return file(call, state: state, width: width)
        case .agents, .agentPrompt, .peerMessage, .received:
            return agentRow(row, state: state, in: context)
        case .notice(_, let text):
            return ConversationLayouts.notice(text, width: width)
        case .compaction(let id, let summary, let idle):
            return compaction(id: id, summary: summary, idle: idle, state: state, in: context)
        case .opening(let opening):
            return ConversationLayouts.appMessage(opening.text(), readingSize: context.readingSize, width: width)
        case .streaming:
            return streaming(state: state, in: context)
        case .queued:
            let frame = CGRect(x: 0, y: 0, width: width, height: state.hostedHeight)
            return RowLayout(width: width, height: state.hostedHeight, slots: [RowSlot(key: hostedSlot, frame: frame)])
        case .card(let entry):
            return CardRows.layout(
                entry, state: state.card, context: state.cardContext, width: width, locale: .current)
        }
    }

    /// A row of the agents: the block of the sub-agents, their prompts open in it, or a card of a
    /// message between agents. Their texts are Markdown, as the agents write them.
    private static func agentRow(_ row: TranscriptRow, state: RowState, in context: RowContext) -> RowLayout {
        let width = context.width
        if case .agents(_, let entries) = row {
            let promptWidth = ConversationLayouts.agentPromptWidth(width)
            var prompts: [String: RowLayout] = [:]
            for entry in entries where state.openTools[entry.id] != nil && !entry.prompt.isEmpty {
                prompts[entry.id] = keyed(
                    entry.prompt, key: PeerMessageText.promptKey(entry.id), state: state, in: context,
                    width: promptWidth)
            }
            return ConversationLayouts.agents(
                title: entries.count > 1
                    ? String(localized: "\(entries.count) sub-agents in parallel", bundle: #bundle)
                    : String(localized: "Sub-agent", bundle: #bundle),
                agents: entries.map {
                    SubagentSummary(
                        id: $0.id, name: $0.name, task: $0.task, status: $0.status, prompt: $0.prompt,
                        clock: $0.start.map { RunningClock(start: $0) })
                },
                prompts: prompts, width: width)
        }
        guard var content = PeerMessageText.content(of: row) else { return .empty(width: width) }
        content.card.senderSessionID = state.senderSessionID
        let body = keyed(
            content.text, key: content.textKey, state: state, in: context,
            width: ConversationLayouts.peerBodyWidth(width))
        let reply = content.reply.map {
            keyed(
                $0, key: content.replyKey, state: state, in: context, width: ConversationLayouts.peerReplyWidth(width))
        }
        return ConversationLayouts.peerMessage(content.card, body: body, reply: reply, width: width)
    }

    /// A text of a row holding several, as Markdown, with its own blocks of code folded or copied.
    private static func keyed(
        _ text: String, key: String, state: RowState, in context: RowContext, width: CGFloat
    ) -> RowLayout {
        var own = RowState()
        own.unfoldedCode = state.unfoldedByKey[key] ?? []
        own.copiedCode = state.copiedByKey[key] ?? []
        return message(text, id: key, state: own, in: context.inner(width: width))
    }

    /// A message of the user: its bubble, or the grey line of the button of a card it stands for.
    private static func userMessage(_ user: UserRow, state: RowState, in context: RowContext) -> RowLayout {
        if user.cardAction != nil { return ConversationLayouts.notice(user.shownText, width: context.width) }
        let pasted = PastedText(user.text, lineLimit: ChatMetrics.pastedLineLimit)
        let isCut = pasted.pastedLineCount != nil && !state.pastedExpanded
        return ConversationLayouts.userMessage(
            text: isCut ? pasted.lead : user.text, images: user.images.compactMap(\.decoded),
            pastedLineCount: isCut ? pasted.pastedLineCount : nil, actions: user.actions,
            showsActions: user.isConfirmed, width: context.width, span: context.bubbleSpan)
    }

    private static func tools(_ entries: [ToolEntry], state: RowState, width: CGFloat) -> RowLayout {
        let lines = ToolPresentation.shown(entries, unfolded: state.toolsUnfolded).map { entry in
            ConversationLayouts.ToolLine(
                id: entry.id, content: ToolPresentation.row(for: entry), isOpen: state.openTools[entry.id] != nil,
                detailHeight: state.openTools[entry.id] ?? 0)
        }
        return ConversationLayouts.tools(
            lines, fold: ToolPresentation.fold(for: entries, unfolded: state.toolsUnfolded), width: width)
    }

    private static func file(_ call: Hubloo_V1_ToolCall, state: RowState, width: CGFloat) -> RowLayout {
        let file = FileDiff(
            path: ToolPresentation.path(of: call), unified: call.diff,
            tag: call.name == "Write" && call.linesRemoved == 0 ? String(localized: "new", bundle: #bundle) : nil)
        return ConversationLayouts.file(
            file, isExpanded: state.fileExpanded ?? (file.lines.count <= FileFold.expandedLineLimit),
            showsAllLines: state.fileAllLines, width: width)
    }

    /// The mark of a compaction, its summary laid out while it is open.
    private static func compaction(
        id: String, summary: String, idle: Bool, state: RowState, in context: RowContext
    ) -> RowLayout {
        let isOpen = state.openTools[id] != nil
        let inner = context.inner(width: ConversationLayouts.wellBodyWidth(context.width))
        let body = isOpen && !summary.isEmpty ? message(summary, id: id, state: state, in: inner) : nil
        return ConversationLayouts.compaction(
            title: NoticeText.compactionTitle(idle: idle),
            summary: summary.isEmpty ? nil : body ?? .empty(width: inner.width),
            isOpen: isOpen, width: context.width)
    }

    /// The texts streaming into items not received yet, one under the other.
    private static func streaming(state: RowState, in context: RowContext) -> RowLayout {
        var result = RowLayout(width: context.width, height: 0)
        var top: CGFloat = 0
        for (index, live) in state.streaming.enumerated() {
            if index > 0 { top += Spacing.l }
            var streaming = state
            streaming.isStreaming = true
            var inner = context
            if index < state.streaming.count - 1 { inner.memo = nil }
            let laid = message(live.text, id: live.id, state: streaming, in: inner)
            result.append(laid.offset(down: top))
            top += laid.height
        }
        result.height = top
        return result
    }

    /// The Markdown of a message laid out; its plain text while a long one renders.
    static func message(_ text: String, id: String, state: RowState, in context: RowContext) -> RowLayout {
        guard !text.isEmpty else { return .empty(width: context.width) }
        let rendered =
            context.markdown(text, id, state.isStreaming)
            ?? RenderedMarkdown(blocks: [.paragraph(AttributedString(text))])
        let layout = MarkdownLayout(
            readingSize: context.readingSize, key: id, unfolded: state.unfoldedCode, copied: state.copiedCode)
        return layout.layout(rendered, width: context.width, memo: context.memo)
    }

    /// Markdown rendered on the spot, as a layout away from the main thread does.
    static func render(_ text: String, id: String, isStreaming: Bool) -> RenderedMarkdown? {
        RenderedMarkdown.render(text, isComplete: !isStreaming)
    }
}
