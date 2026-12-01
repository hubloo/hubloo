import Composer
import DesignSystem
import Kit
import SwiftUI

/// The rules of the chat that are not drawing.
enum ChatMetrics {
    /// A message longer than this many lines was pasted: it shows as a pill.
    static let pastedLineLimit = 12
}

/// One row of the conversation.
struct TranscriptRowView: View {
    let row: TranscriptRow
    let model: ChatModel

    var body: some View {
        switch row {
        case .user(let user):
            UserMessageRow(row: user, model: model)
        case .agentText(let id, let text, let followsLive):
            if followsLive {
                LiveTextRow(id: id, text: text, model: model)
            } else if !text.isEmpty {
                AgentTextRow(id: id, text: text, isStreaming: false, cache: model.renderCache)
            }
        case .tools(_, let entries):
            ToolRows(entries: entries, model: model)
        case .file(let id, let call):
            FileRow(id: id, call: call, cache: model.renderCache)
        case .agents(_, let entries):
            AgentGroupBlock(
                entries.count > 1 ? "\(entries.count) sous-agents en parallèle" : "Sous-agent",
                agents: entries.map { SubagentSummary(id: $0.id, name: $0.name, task: $0.task, status: $0.status) }
            ) { model.openAgent($0) }
        case .plan(let id, let text, let followsLive):
            if followsLive {
                LivePlanRow(id: id, text: text, model: model)
            } else {
                PlanRow(id: id, text: text, isStreaming: false, cache: model.renderCache)
            }
        case .notice(_, let text):
            Text(text).textStyle(.subtitle).frame(maxWidth: .infinity)
        case .compaction(let id, let summary):
            CompactionRow(id: id, summary: summary, model: model)
        case .queued(let message):
            QueuedMessageBubble(
                message.text, isRefused: message.isRefused,
                onSendNow: { Task { await model.composer.sendNow(message) } },
                onCancel: { model.composer.cancel(message) })
        case .streaming:
            StreamingRows(model: model)
        }
    }
}

/// The last text of the conversation, with the text streamed since its item: the only text row
/// that reads the live state, so the text being written redraws it alone.
private struct LiveTextRow: View {
    let id: String
    let text: String
    let model: ChatModel

    var body: some View {
        let full = text + model.liveText(of: id)
        if !full.isEmpty {
            AgentTextRow(id: id, text: full, isStreaming: model.isBusy, cache: model.renderCache)
        }
    }
}

/// The mark of a compaction: the rows above stay, and the summary the agent reads in their place
/// opens under it like the detail of a tool row, kept open or closed by the model.
private struct CompactionRow: View {
    let id: String
    let summary: String
    let model: ChatModel

    var body: some View {
        let isOpen = model.isDetailOpen(id)
        CompactionMarker(NoticeText.compactedLine, isOpen: isOpen, hasSummary: !summary.isEmpty) {
            model.toggleDetail(id)
        } summary: {
            // A closed mark renders nothing of its summary.
            if isOpen {
                AgentTextRow(id: id, text: summary, isStreaming: false, cache: model.renderCache)
            }
        }
    }
}

/// The text streaming into items not received yet.
private struct StreamingRows: View {
    let model: ChatModel

    var body: some View {
        ForEach(model.streamingTexts, id: \.id) { live in
            AgentTextRow(id: live.id, text: live.text, isStreaming: true, cache: model.renderCache)
        }
    }
}

/// The last plan of the conversation, with the text streamed since its item.
private struct LivePlanRow: View {
    let id: String
    let text: String
    let model: ChatModel

    var body: some View {
        PlanRow(id: id, text: text + model.liveText(of: id), isStreaming: model.isBusy, cache: model.renderCache)
    }
}

/// A plan, its Markdown rendered once and kept; its plain text shows while a long one renders.
private struct PlanRow: View {
    let id: String
    let text: String
    let isStreaming: Bool
    let cache: RenderCache

    var body: some View {
        PlanCard(
            cache.markdown(text, id: id, isStreaming: isStreaming)
                ?? RenderedMarkdown(blocks: [.paragraph(AttributedString(text))]))
    }
}

/// A message of the user: its bubble with the actions under the pointer, a pasted text as a pill
/// that opens it at once.
private struct UserMessageRow: View {
    let row: UserRow
    let model: ChatModel
    @State private var isExpanded = false

    var body: some View {
        let pasted = PastedText(row.text, lineLimit: ChatMetrics.pastedLineLimit)
        VStack(alignment: .trailing, spacing: Spacing.xs) {
            if let lineCount = pasted.pastedLineCount, !isExpanded {
                if !pasted.lead.isEmpty { UserBubble(pasted.lead, actions: row.actions, onAction: actions) }
                PastedTextPill(lineCount: lineCount) { isExpanded = true }
            } else {
                UserBubble(row.text, actions: row.actions, onAction: actions)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// A pending message has no actions: nothing of it is on the service yet.
    private var actions: ((UserMessageAction) -> Void)? {
        guard row.isConfirmed else { return nil }
        return { action in Task { await model.perform(action, on: row) } }
    }
}

/// Text of the agent, rendered once and kept; its plain text shows while a long one renders.
private struct AgentTextRow: View {
    let id: String
    let text: String
    let isStreaming: Bool
    let cache: RenderCache

    var body: some View {
        if let rendered = cache.markdown(text, id: id, isStreaming: isStreaming) {
            AgentMessage(rendered)
        } else {
            AgentText(AttributedString(text))
        }
    }
}

/// The card of a file, its diff parsed once and kept; a long diff starts folded.
private struct FileRow: View {
    let id: String
    let call: Hubloo_V1_ToolCall
    let cache: RenderCache

    var body: some View {
        let file = cache.diff(
            call.diff, path: ToolPresentation.path(of: call), isNew: call.name == "Write" && call.linesRemoved == 0,
            id: id)
        FileCard(file, isExpanded: file.lines.count <= FileFold.expandedLineLimit)
    }
}

/// FileFold says when a file card starts folded.
enum FileFold {
    static let expandedLineLimit = 40
}

/// Consecutive small actions, one line each, the detail of an open one under it. Which lines are
/// open is kept by the model, and a click shows or hides a detail at once.
private struct ToolRows: View {
    let entries: [ToolEntry]
    let model: ChatModel

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxxs) {
            ForEach(entries) { entry in
                let isOpen = model.isDetailOpen(entry.id)
                ToolRow(ToolPresentation.row(for: entry), isOpen: isOpen) {
                    model.toggleDetail(entry.id)
                } detail: {
                    // A closed line reads nothing of its call: its input and its output are parsed
                    // only when it opens.
                    if isOpen {
                        ToolDetailView(detail: ToolPresentation.detail(for: entry), isRunning: entry.isRunning)
                    }
                }
            }
        }
    }
}

/// What a tool row opens under it. While the call runs, a running line stands where its result
/// will come, rather than an empty result.
struct ToolDetailView: View {
    let detail: ToolDetail
    let isRunning: Bool

    var body: some View {
        ChipDetail {
            switch detail {
            case .files(let entries):
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in line(entry) }
                if isRunning { RunningLine() }
            case .lines(let entries, let more):
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in line(entry) }
                if more > 0 { DetailLine("+ \(Format.count(more)) autres", mono: false) }
                if isRunning { RunningLine() }
            case .output(let command, let lines):
                LongOutput(command: command, lines: lines, isRunning: isRunning)
            case .raw(let input, let output):
                DetailWell { Text(input).textStyle(.mono, tone: .secondary).textSelection(.enabled) }
                if !output.isEmpty || isRunning {
                    LongOutput(lines: ToolPresentation.resultLines(output, keepBlank: true), isRunning: isRunning)
                }
            }
        }
    }

    private func line(_ entry: DetailEntry) -> DetailLine {
        DetailLine(entry.text, symbol: entry.symbol, value: entry.value, mono: entry.mono)
    }
}

/// PastedText cuts a long message: the lines typed before the pasted block stay in the bubble, the
/// rest shows as "Texte collé · N lignes".
struct PastedText: Equatable {
    let lead: String
    /// The lines of the pasted block, nil for a message short enough to show whole.
    let pastedLineCount: Int?

    init(_ text: String, lineLimit: Int) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > lineLimit else {
            lead = text
            pastedLineCount = nil
            return
        }
        // What was typed is the first paragraph when it is short, the first line otherwise.
        let paragraph = lines.prefix { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let leadCount = paragraph.count <= 3 ? paragraph.count : 1
        lead = lines.prefix(leadCount).joined(separator: "\n")
        pastedLineCount = lines.dropFirst(leadCount).drop { $0.trimmingCharacters(in: .whitespaces).isEmpty }.count
    }
}
