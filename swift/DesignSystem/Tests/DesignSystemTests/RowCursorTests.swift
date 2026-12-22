import AppKit
import Testing

@testable import DesignSystem

/// The pointer over a row: a hand over what a click runs or opens, an I-beam over the text a
/// reader selects, the arrow over the labels of the row and the empty space.
@MainActor
@Suite struct RowCursorTests {
    private let width: CGFloat = 600

    private func message(_ markdown: String) -> RowLayout {
        MarkdownLayout(readingSize: .medium, key: "m").layout(RenderedMarkdown.render(markdown), width: width)
    }

    private func canvas(_ layout: RowLayout) -> RowCanvas {
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: layout.width, height: layout.height))
        canvas.rowLayout = layout
        return canvas
    }

    @Test func theTextOfAMessageTakesAnIBeamAndItsLinkAHand() throws {
        let layout = message("Read [the docs](https://example.com) first.")
        let canvas = canvas(layout)
        let block = try #require(SelectionText.blocks(of: layout).first)
        let start = CGPoint(x: block.origin.x + 2, y: block.origin.y + block.block.size.height / 2)
        #expect(canvas.cursor(at: start) == .text)
        let link = try #require(block.block.rects(for: NSRange(location: 6, length: 3)).first)
        let onLink = CGPoint(x: block.origin.x + link.midX, y: block.origin.y + link.midY)
        #expect(canvas.cursor(at: onLink) == .link)
        // Below the last line, out of the text.
        #expect(canvas.cursor(at: CGPoint(x: width - 2, y: layout.height + 10)) == .arrow)
    }

    @Test func theCopyOfACodeBlockTakesAHandAndItsLanguageTheArrow() throws {
        let layout = message("```swift\nlet x = 1\n```")
        let canvas = canvas(layout)
        let copy = try #require(layout.hits.first { if case .copy = $0.action { true } else { false } })
        #expect(canvas.cursor(at: CGPoint(x: copy.frame.midX, y: copy.frame.midY)) == .link)
        let code = try #require(SelectionText.blocks(of: layout).first)
        #expect(canvas.cursor(at: CGPoint(x: code.origin.x + 2, y: code.origin.y + 4)) == .text)
        // The language, a label of the row the reader does not select.
        let label = try #require(layout.texts.first { !$0.block.isSelectable && $0.block.text.string == "swift" })
        #expect(canvas.cursor(at: CGPoint(x: label.origin.x + 2, y: label.origin.y + 4)) == .arrow)
    }

    @Test func aToolRowTakesAHand() throws {
        let lines = [
            ConversationLayouts.ToolLine(
                id: "a", content: ToolRowContent(kind: .read, subject: "main.swift"), isOpen: false, detailHeight: 0)
        ]
        let layout = ConversationLayouts.tools(lines, width: width)
        let hit = try #require(layout.hits.first)
        #expect(canvas(layout).cursor(at: CGPoint(x: hit.frame.midX, y: hit.frame.midY)) == .link)
    }

    @Test func belowTheFoldOfABlockOfCodeTheTextTakesNoIBeam() throws {
        // Long lines that wrap: the text of the fold runs far below what it shows.
        let lines = (1...40).map { "let value\($0) = \"" + String(repeating: "a wrapped line ", count: 10) + "\"" }
        let layout = message("```swift\n" + lines.joined(separator: "\n") + "\n```")
        let canvas = canvas(layout)
        let folded = try #require(
            layout.items.first { item in
                if case .text(let block, _, let clip) = item { block.isSelectable && clip != nil } else { false }
            })
        guard case .text(let block, let origin, let clip?) = folded else { return }
        let bottom = origin.y + block.size.height
        #expect(bottom > clip.maxY + 40, "the text runs past its fold")
        #expect(canvas.cursor(at: CGPoint(x: clip.minX + 4, y: clip.minY + 4)) == .text)
        let below = stride(from: clip.maxY + 1, to: bottom, by: 2)
            .map { CGPoint(x: clip.minX + 4, y: $0) }
            .first { point in !layout.hits.contains { $0.frame.contains(point) } }
        #expect(canvas.cursor(at: try #require(below)) == .arrow)
    }

    @Test func theMarkOfACompactionTakesAHandAndItsSummaryAnIBeam() throws {
        let summary = message("The agent read the module and fixed the login.")
        let layout = ConversationLayouts.compaction(
            title: "Conversation compacted", summary: summary, isOpen: true, width: width)
        let canvas = canvas(layout)
        let toggle = try #require(layout.hits.first)
        #expect(canvas.cursor(at: CGPoint(x: toggle.frame.midX, y: toggle.frame.midY)) == .link)
        let text = try #require(SelectionText.blocks(of: layout).first)
        #expect(canvas.cursor(at: CGPoint(x: text.origin.x + 2, y: text.origin.y + 4)) == .text)
        let bare = ConversationLayouts.compaction(
            title: "Conversation compacted", summary: nil, isOpen: false, width: width)
        #expect(self.canvas(bare).cursor(at: CGPoint(x: width / 2, y: bare.height / 2)) == .arrow, "it opens nothing")
    }

    @Test func aSubAgentTakesAHandItsTitleTheArrowAndItsPromptAnIBeam() throws {
        let agent = SubagentSummary(
            id: "x", name: "Explore", task: "reads the module", status: .done, prompt: "Read the auth module.")
        let prompt = message(agent.prompt)
        let layout = ConversationLayouts.agents(
            title: "Sub-agent", agents: [agent], prompts: ["x": prompt], width: width)
        let canvas = canvas(layout)
        let open = try #require(layout.hits.first)
        #expect(canvas.cursor(at: CGPoint(x: open.frame.midX, y: open.frame.midY)) == .link)
        let title = try #require(layout.texts.first { $0.block.text.string == "Sub-agent" })
        #expect(canvas.cursor(at: CGPoint(x: title.origin.x + 2, y: title.origin.y + 4)) == .arrow)
        let text = try #require(SelectionText.blocks(of: layout).first)
        #expect(canvas.cursor(at: CGPoint(x: text.origin.x + 2, y: text.origin.y + 4)) == .text)
    }

    @Test func aMessageBetweenAgentsTakesAnIBeamOverItsTextsAndTheArrowOverItsHeaders() throws {
        let card = ConversationLayouts.PeerMessageCard(
            header: "To reviewer", replyHeader: "Reply from reviewer", status: .done)
        let body = message("Look at login.go.")
        let layout = ConversationLayouts.peerMessage(card, body: body, reply: nil, width: width)
        let canvas = canvas(layout)
        let header = try #require(layout.texts.first { $0.block.text.string == "To reviewer" })
        #expect(canvas.cursor(at: CGPoint(x: header.origin.x + 2, y: header.origin.y + 4)) == .arrow)
        let text = try #require(SelectionText.blocks(of: layout).first)
        #expect(canvas.cursor(at: CGPoint(x: text.origin.x + 2, y: text.origin.y + 4)) == .text)
    }

    @Test func theSenderOfAMessageTakesAHandOnceItOpensItsSession() throws {
        let card = ConversationLayouts.PeerMessageCard(header: "Sent by reviewer", senderSessionID: "ses_2")
        let layout = ConversationLayouts.peerMessage(card, body: message("Look."), reply: nil, width: width)
        let header = try #require(layout.texts.first { $0.block.text.string == "Sent by reviewer" })
        let hit = try #require(layout.hits.first)
        #expect(hit.action == .command(ConversationLayouts.openSenderCommand("ses_2")))
        #expect(canvas(layout).cursor(at: CGPoint(x: header.origin.x + 2, y: header.origin.y + 4)) == .link)
        #expect(hit.frame.maxX < width / 2, "the rest of the line opens nothing")
    }

    @Test func theHeaderOfAFileTakesAHandAndItsLinesAnIBeam() throws {
        let file = FileDiff(path: "/src/a.swift", unified: "@@ -1,2 +1,2 @@\n let a = 1\n-let b = 2\n+let b = 3")
        let layout = ConversationLayouts.file(file, isExpanded: true, showsAllLines: true, width: width)
        let canvas = canvas(layout)
        let toggle = try #require(layout.hits.first { $0.action == .command(ConversationLayouts.toggleFileCommand) })
        #expect(canvas.cursor(at: CGPoint(x: toggle.frame.midX, y: toggle.frame.midY)) == .link)
        let line = try #require(SelectionText.blocks(of: layout).last)
        #expect(canvas.cursor(at: CGPoint(x: line.origin.x + 2, y: line.origin.y + 4)) == .text)
    }

    @Test func theActionsShownUnderThePointerTakeAHandOnceTheyShow() throws {
        let layout = ConversationLayouts.userMessage(
            text: "Bonjour", pastedLineCount: nil, actions: [.copy], showsActions: true, width: width)
        let canvas = canvas(layout)
        let copy = try #require(layout.hits.first)
        let point = CGPoint(x: copy.frame.midX, y: copy.frame.midY)
        #expect(canvas.cursor(at: point) != .link, "hidden until the pointer is over the row")
        canvas.pointerMoved(to: point)
        #expect(canvas.cursor(at: point) == .link)
    }

    @Test func aViewOfItsOwnInARowSetsItsOwnCursor() throws {
        let lines = [
            ConversationLayouts.ToolLine(
                id: "a", content: ToolRowContent(kind: .read, subject: "main.swift"), isOpen: true, detailHeight: 80)
        ]
        let layout = ConversationLayouts.tools(lines, width: width)
        let slot = try #require(layout.slots.first)
        #expect(canvas(layout).cursor(at: CGPoint(x: slot.frame.midX, y: slot.frame.midY)) == nil)
    }

    @Test func eachCursorIsAppKitsOwn() {
        #expect(RowCursor.arrow.nsCursor == .arrow)
        #expect(RowCursor.text.nsCursor == .iBeam)
        #expect(RowCursor.link.nsCursor == .pointingHand)
    }
}
