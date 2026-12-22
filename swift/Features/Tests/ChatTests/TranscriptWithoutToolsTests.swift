import Composer
import DesignSystem
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import Chat

/// The rows of a conversation whose work the settings hide: the tools, the files changed, the
/// sub-agents and the messages to them leave, the conversation stays.
@Suite struct TranscriptWithoutToolsTests {
    private func describe(_ rows: [TranscriptRow]) -> [String] {
        rows.compactMap { row in
            switch row {
            case .user(let user): "user:\(user.text)"
            case .agentText(_, let text, let followsLive): "text:\(text)" + (followsLive ? " (live)" : "")
            case .tools(_, let entries):
                "tools:" + entries.map { $0.calls.map(\.name).joined(separator: "+") }.joined(separator: ",")
            case .file(_, let call): "file:\(call.filePath)"
            case .agents(_, let entries): "agents:" + entries.map(\.name).joined(separator: ",")
            case .plan(_, let text, _): "plan:\(PlanOutline(markdown: text).steps.count)"
            case .notice(_, let text): "notice:\(text)"
            case .card(let entry): "card:\(entry.card.title)"
            case .queued, .streaming, .compaction, .agentPrompt, .peerMessage, .received, .opening: nil
            }
        }
    }

    @Test func leavesTheWorkOfTheAgentOutAndKeepsTheConversation() {
        var builder = ItemBuilder()
        builder.user("go")
        builder.tool("Read", input: #"{"file_path":"a.ts"}"#)
        builder.text("Je regarde")
        builder.tool("Edit", input: "{}", filePath: "a.ts", diff: "+x")
        builder.tool("Agent", input: #"{"description":"audite"}"#)
        builder.tool("SendMessage", input: #"{"to":"audite","summary":"s","message":"m"}"#)
        builder.tool("mcp__hubloo__show_timeline", input: "{}")
        builder.card(
            .with {
                $0.title = "Deploys"
                $0.timeline = .init()
            })
        builder.card(
            .with {
                $0.title = "Ship?"
                $0.state = .waiting
                $0.choice = .init()
            })
        builder.compaction(summary: "s")
        builder.plan("1. a")
        builder.tool("Bash", input: #"{"command":"make"}"#)
        builder.text("Fini")
        var items = builder.items
        var notice = Hubloo_V1_Item()
        notice.id = "itm_notice"
        notice.notice = .with { $0.kind = .resumedAfterRestart }
        items.insert(notice, at: items.count - 1)
        let line = NoticeText.line(of: notice.notice)
        let isPeerMessage = { (row: TranscriptRow) in if case .peerMessage = row { true } else { false } }
        let isCompaction = { (row: TranscriptRow) in if case .compaction = row { true } else { false } }

        let shown = TranscriptBuilder().rows(for: items)
        #expect(
            describe(shown) == [
                "user:go", "tools:Read", "text:Je regarde", "file:a.ts", "agents:audite", "card:Deploys", "card:Ship?",
                "plan:1", "tools:Bash", "notice:\(line)", "text:Fini (live)",
            ])
        #expect(shown.contains(where: isPeerMessage), "the message to the sub-agent shows with the work")
        #expect(shown.contains(where: isCompaction))

        let conversation = TranscriptBuilder(showsToolsAndEdits: false).rows(for: items)
        #expect(
            describe(conversation) == [
                "user:go", "text:Je regarde", "card:Deploys", "card:Ship?", "plan:1", "notice:\(line)",
                "text:Fini (live)",
            ])
        #expect(!conversation.contains(where: isPeerMessage))
        #expect(conversation.contains(where: isCompaction), "the compaction stays with the conversation")
    }
}
