import AppKit
import SwiftUI
import Testing

@testable import DesignSystem

@Suite struct TranscriptLayoutTests {
    private let width: CGFloat = 600

    private func texts(_ layout: RowLayout) -> [String] {
        layout.texts.map(\.block.text.string)
    }

    @Test func aMessageStacksItsBlocksInOrder() {
        let rendered = RenderedMarkdown.render("## Titre\n\nUn paragraphe.\n\n- un\n- deux")
        let layout = MarkdownLayout(readingSize: .medium, key: "m").layout(rendered, width: width)
        #expect(texts(layout).contains("Titre"))
        #expect(texts(layout).contains("Un paragraphe."))
        let tops = layout.texts.map(\.origin.y)
        #expect(tops == tops.sorted())
        #expect(layout.height >= (layout.texts.last.map { $0.origin.y + $0.block.size.height } ?? 0))
    }

    @Test func aLongBlockOfCodeIsFoldedUntilUnfolded() {
        let code = (1...40).map { "let value\($0) = \($0)" }.joined(separator: "\n")
        let rendered = RenderedMarkdown.render("```swift\n\(code)\n```")
        let folded = MarkdownLayout(readingSize: .medium, key: "m").layout(rendered, width: width)
        let unfolded = MarkdownLayout(readingSize: .medium, key: "m", unfolded: [0]).layout(rendered, width: width)
        #expect(folded.height < unfolded.height)
        let commands = folded.hits.map(\.action)
        #expect(commands.contains(.command(MarkdownLayout.foldCommand(key: "m", code: 0))))
        #expect(commands.contains(.copy(code, key: MarkdownLayout.copyCommand(key: "m", code: 0))))
        #expect(texts(unfolded).contains(ContentFold.title(lineCount: 40, isExpanded: true)))
    }

    @Test func aCopiedBlockSaysSo() {
        let rendered = RenderedMarkdown.render("```\nmake test\n```")
        let layout = MarkdownLayout(readingSize: .medium, key: "m", copied: [0]).layout(rendered, width: width)
        #expect(texts(layout).contains("Copied"))
    }

    @Test func columnsFitTheirNaturalWidthsAndTheLastFillsTheRest() {
        let widths = MarkdownLayout.fitColumns([100, 80], into: 300, minimum: 40)
        #expect(widths == [100, 200])
    }

    @Test func aTableTooWideNarrowsItsWidestColumnsFirst() {
        let widths = MarkdownLayout.fitColumns([300, 100, 100], into: 400, minimum: 40)
        #expect(abs(widths.reduce(0, +) - 400) < 1)
        #expect(widths[1] == 100 && widths[2] == 100)
        #expect(widths[0] == 200)
    }

    @Test func aTableLaysOutEveryCell() {
        let rendered = RenderedMarkdown.render("| A | B |\n| --- | --- |\n| un | deux |\n| trois | quatre |")
        let layout = MarkdownLayout(readingSize: .medium, key: "m").layout(rendered, width: width)
        #expect(Set(texts(layout)).isSuperset(of: ["A", "B", "un", "deux", "trois", "quatre"]))
    }

    @Test func theMemoKeepsTheBlocksATokenDidNotChange() {
        let memo = MarkdownMemoLayout()
        let layout = MarkdownLayout(readingSize: .medium, key: "m")
        var markdownMemo = MarkdownMemo()
        let first = RenderedMarkdown.render("Premier paragraphe.\n\nDeuxième", isComplete: false, memo: &markdownMemo)
        let before = layout.layout(first, width: width, memo: memo)
        let second = RenderedMarkdown.render(
            "Premier paragraphe.\n\nDeuxième mot", isComplete: false, memo: &markdownMemo)
        let after = layout.layout(second, width: width, memo: memo)
        // The first block is the same text laid out once; the block written is laid out again.
        #expect(before.texts[0].block === after.texts[0].block)
        #expect(before.texts[1].block !== after.texts[1].block)
        #expect(after.texts[1].block.text.string == "Deuxième mot")
    }

    @Test func theMemoLaysOutAgainAtAnotherWidth() {
        let memo = MarkdownMemoLayout()
        let layout = MarkdownLayout(readingSize: .medium, key: "m")
        var markdownMemo = MarkdownMemo()
        let rendered = RenderedMarkdown.render("Un paragraphe.", isComplete: false, memo: &markdownMemo)
        let wide = layout.layout(rendered, width: width, memo: memo)
        let narrow = layout.layout(rendered, width: 300, memo: memo)
        #expect(wide.texts[0].block !== narrow.texts[0].block)
    }

    @Test func aUserMessageShowsItsActionsUnderThePointerOnly() {
        let layout = ConversationLayouts.userMessage(
            text: "Bonjour", pastedLineCount: nil, actions: UserMessageAction.allCases, showsActions: true, width: width
        )
        #expect(layout.hoverItems.count == UserMessageAction.allCases.count)
        #expect(layout.hits.allSatisfy { $0.onlyWhileHovered })
        let bubble = layout.items.compactMap { item -> CGRect? in
            if case .bubble(let rect, _) = item { rect } else { nil }
        }.first
        // The bubble sits on the right.
        #expect(abs((bubble?.maxX ?? 0) - width) < 0.5)
    }

    @MainActor
    @Test func theRowOfABubbleOfferedNoBoundIsAsWideAsItsBubble() {
        let row = NSHostingController(rootView: BubbleRow { Color.clear.frame(width: 120, height: 30) })
        let unbounded = row.sizeThatFits(in: CGSize(width: CGFloat.infinity, height: .infinity))
        #expect(unbounded == CGSize(width: 120, height: 30))
        // Offered a width, it takes all of it, its bubble on the right.
        let bounded = row.sizeThatFits(in: CGSize(width: 400, height: CGFloat.infinity))
        #expect(bounded == CGSize(width: 400, height: 30))
    }

    @Test(arguments: [CGFloat(392), 1_000, 2_512])
    func aLongUserMessageFillsItsShareOnTheRight(width: CGFloat) throws {
        let text = String(repeating: "Un long message qui remplit sa bulle. ", count: 120)
        let layout = ConversationLayouts.userMessage(
            text: text, pastedLineCount: nil, actions: [], showsActions: false, width: width)
        let bubble = try #require(
            layout.items.compactMap { item -> CGRect? in
                if case .bubble(let rect, _) = item { rect } else { nil }
            }.first)
        #expect(abs(bubble.maxX - width) < 0.5)
        #expect(bubble.width <= Size.bubble(in: width) + 0.5)
        // The text wraps short of the end of its share by a word at most.
        #expect(bubble.width > Size.bubble(in: width) - Size.bubbleIndent)
    }

    @Test(arguments: [CGFloat(392), 1_000, 2_512])
    func aParagraphAndABlockOfCodeRunTheWholeWidth(width: CGFloat) {
        let paragraph = String(repeating: "Le texte de la réponse court sur toute la largeur. ", count: 120)
        let code = String(repeating: "let value = compute(value) ", count: 120)
        let rendered = RenderedMarkdown.render("\(paragraph)\n\n```swift\n\(code)\n```")
        let layout = MarkdownLayout(readingSize: .medium, key: "m").layout(rendered, width: width)
        let text = layout.texts.first { $0.block.text.string.hasPrefix("Le texte") }
        #expect((text?.block.size.width ?? 0) > width - Size.bubbleIndent)
        #expect((text?.block.size.width ?? .infinity) <= width + 0.5)
        let fills = layout.items.compactMap { item -> CGRect? in
            if case .fill(let rect, _, _) = item { rect } else { nil }
        }
        #expect(fills.contains { abs($0.minX) < 0.5 && abs($0.maxX - width) < 0.5 }, "\(fills)")
    }

    @Test func aPendingMessageHasNoActions() {
        let layout = ConversationLayouts.userMessage(
            text: "Bonjour", pastedLineCount: nil, actions: [.copy], showsActions: false, width: width)
        #expect(layout.hits.isEmpty)
        #expect(layout.hoverItems.isEmpty)
    }

    @Test func aPastedTextShowsAsAPillThatOpens() {
        let layout = ConversationLayouts.userMessage(
            text: "Voici", pastedLineCount: 240, actions: [], showsActions: false, width: width)
        #expect(texts(layout).contains(PastedTextPill.title(lineCount: 240)))
        #expect(layout.hits.map(\.action) == [.command(ConversationLayouts.expandPastedCommand)])
    }

    @Test func anOpenToolLineKeepsASlotForItsDetail() {
        let lines = [
            ConversationLayouts.ToolLine(
                id: "a", content: ToolRowContent(kind: .read, subject: "main.swift"), isOpen: false, detailHeight: 0),
            ConversationLayouts.ToolLine(
                id: "b", content: ToolRowContent(kind: .command, subject: "make test", mono: true, result: .running),
                isOpen: true, detailHeight: 80),
        ]
        let layout = ConversationLayouts.tools(lines, width: width)
        #expect(layout.slots.map(\.key) == [ConversationLayouts.detailSlot("b")])
        #expect(layout.slots.first?.frame.height == 80)
        #expect(layout.hits.map(\.action) == lines.map { .command(ConversationLayouts.toggleCommand($0.id)) })
        // A running line turns a spinner the render server animates.
        #expect(layout.items.contains { if case .spinner = $0 { true } else { false } })
        #expect(layout.height >= (layout.slots.first?.frame.maxY ?? 0))
    }

    @Test func aLongDiffShowsItsFirstLinesUntilAsked() {
        let diff = "@@ -1,30 +1,30 @@\n" + (1...30).map { "+line \($0)" }.joined(separator: "\n")
        let file = FileDiff(path: "/src/a.swift", unified: diff)
        let folded = ConversationLayouts.file(file, isExpanded: true, showsAllLines: false, width: width)
        let whole = ConversationLayouts.file(file, isExpanded: true, showsAllLines: true, width: width)
        let closed = ConversationLayouts.file(file, isExpanded: false, showsAllLines: false, width: width)
        #expect(closed.height < folded.height)
        #expect(folded.height < whole.height)
        #expect(folded.hits.map(\.action).contains(.command(ConversationLayouts.toggleAllLinesCommand)))
        #expect(closed.hits.map(\.action) == [.command(ConversationLayouts.toggleFileCommand)])
    }

    @Test func aSubAgentOpensOnAClick() {
        let agents = [SubagentSummary(id: "x", name: "Explore", task: "lire le module", status: .done)]
        let layout = ConversationLayouts.agents(title: "Sub-agent", agents: agents, width: width)
        #expect(layout.hits.map(\.action) == [.command(ConversationLayouts.openAgentCommand("x"))])
        #expect(texts(layout).contains("Explore"))
    }

    private func body(_ text: String, width: CGFloat) -> RowLayout {
        MarkdownLayout(readingSize: .medium, key: "b").layout(RenderedMarkdown.render(text), width: width)
    }

    @Test func theChevronOfASubAgentShowsItsPromptUnderItsLine() {
        let agent = SubagentSummary(
            id: "x", name: "Explore", task: "lire le module", status: .done, prompt: "Lis le module auth.")
        let closed = ConversationLayouts.agents(title: "Sub-agent", agents: [agent], width: width)
        #expect(closed.hits.last?.action == .command(ConversationLayouts.toggleAgentPromptCommand("x")))
        #expect(closed.hits.last?.label == "Prompt of Explore")
        #expect(!texts(closed).contains(agent.prompt))
        let prompt = body(agent.prompt, width: ConversationLayouts.agentPromptWidth(width))
        let open = ConversationLayouts.agents(title: "Sub-agent", agents: [agent], prompts: ["x": prompt], width: width)
        #expect(texts(open).contains(agent.prompt))
        #expect(open.height > closed.height)
        #expect(SelectionText.blocks(of: open).map(\.block.text.string) == [agent.prompt])
    }

    @Test func aMessageBetweenAgentsStacksItsHeaderTextAndReply() {
        let card = ConversationLayouts.PeerMessageCard(
            header: "To reviewer", replyHeader: "Reply from reviewer", status: .done)
        let text = body("Regarde login.go.", width: ConversationLayouts.peerBodyWidth(width))
        let reply = body("C’est échappé.", width: ConversationLayouts.peerReplyWidth(width))
        let layout = ConversationLayouts.peerMessage(card, body: text, reply: reply, width: width)
        #expect(texts(layout) == ["To reviewer", "Regarde login.go.", "Reply from reviewer", "C’est échappé."])
        let tops = layout.texts.map(\.origin.y)
        #expect(tops == tops.sorted())
        #expect(SelectionText.blocks(of: layout).map(\.block.text.string) == ["Regarde login.go.", "C’est échappé."])
        let bare = ConversationLayouts.peerMessage(card, body: text, reply: nil, width: width)
        #expect(bare.height < layout.height)
    }

    @Test func anItemIsTheSameAsItselfOnly() {
        let block = TextBlock(NSAttributedString(string: "a"), width: 100)
        let other = TextBlock(NSAttributedString(string: "a"), width: 100)
        #expect(DrawItem.text(block, origin: .zero, clip: nil).isSame(as: .text(block, origin: .zero, clip: nil)))
        #expect(!DrawItem.text(block, origin: .zero, clip: nil).isSame(as: .text(other, origin: .zero, clip: nil)))
        #expect(
            !DrawItem.text(block, origin: .zero, clip: nil).isSame(
                as: .text(block, origin: CGPoint(x: 0, y: 1), clip: nil)))
    }

    @Test func aTextFindsTheLinkUnderAPoint() throws {
        let url = try #require(URL(string: "https://example.com"))
        let text = NSMutableAttributedString(string: "voir ")
        text.append(NSAttributedString(string: "le site", attributes: [.link: url]))
        let block = TextBlock(text, width: 400)
        let linkX = block.rects(for: NSRange(location: 6, length: 1)).first?.midX ?? 0
        #expect(block.link(at: CGPoint(x: linkX, y: block.size.height / 2)) == url)
        #expect(block.link(at: CGPoint(x: 1, y: block.size.height / 2)) == nil)
        #expect(block.link(at: CGPoint(x: 399, y: block.size.height / 2)) == nil)
    }

    @MainActor
    @Test func aTallRowKeepsItsBandsWithinItsReachAlone() {
        let paragraphs = (0..<400).map { "Paragraphe \($0) de la réponse." }.joined(separator: "\n\n")
        let layout = MarkdownLayout(readingSize: .medium, key: "m").layout(.render(paragraphs), width: width)
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 900, height: layout.height))
        canvas.rowLayout = layout
        canvas.reach = CGRect(x: 0, y: 2_000, width: 900, height: 900)
        canvas.layout()
        // Two or three bands cover the reach, never the dozens of the whole row.
        #expect(layout.height > RowCanvas.bandHeight * 10)
        #expect((1...3).contains(canvas.bandCount))
        let bands = canvas.subviews.filter { !canvas.hostedViews.contains($0) }
        #expect(bands.allSatisfy { $0.frame.width == width && $0.frame.minX == canvas.contentOrigin.x })
    }

    @MainActor
    @Test func voiceOverReadsTheActionsTheirStateAndTheLinks() throws {
        let url = try #require(URL(string: "https://example.com"))
        var rendered = AttributedString("voir le site")
        rendered.link = url
        let message = MarkdownLayout(readingSize: .medium, key: "m").layout(
            RenderedMarkdown(blocks: [.paragraph(rendered)]), width: width)
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: width, height: message.height))
        canvas.rowLayout = message
        let link = try #require(canvas.accessibilityChildren()?.compactMap { $0 as? RowAccessibilityLink }.first)
        #expect(link.url == url)
        #expect(link.accessibilityRole() == .link)
        let lines = [
            ConversationLayouts.ToolLine(
                id: "a", content: ToolRowContent(kind: .read, subject: "main.swift"), isOpen: true, detailHeight: 10)
        ]
        canvas.rowLayout = ConversationLayouts.tools(lines, width: width)
        let button = try #require(canvas.accessibilityChildren()?.first as? RowAccessibilityButton)
        #expect(button.isAccessibilityExpanded())
        #expect(button.accessibilityValue() as? String == AccessibilityText.expanded(true))
    }

    @Test func theActionsOfAMessageSayWhatTheyDoUnderThePointer() {
        let layout = ConversationLayouts.userMessage(
            text: "Bonjour", pastedLineCount: nil, actions: [.copy], showsActions: true, width: width)
        #expect(layout.hits.map(\.help) == [UserMessageAction.copy.title])
    }

    @Test func codeTakesTheColorsOfItsKinds() {
        let snippet = CodeSnippet("let left = 1", language: "swift")
        let text = NativeText.code(snippet.code, spans: snippet.spans, readingSize: .medium)
        let keyword = text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(keyword == NativeColor.syntax(.keyword).nsColor)
    }
}

/// The strokes of charts, diagrams and annotations.
extension TranscriptLayoutTests {
    @Test func strokeIsDrawnAndOffset() throws {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 10, y: 20))
        path.addLine(to: CGPoint(x: 110, y: 70))
        let stroke = DrawItem.stroke(RowPath(path), color: .textPrimary, width: 4, dash: [])
        path.addLine(to: CGPoint(x: 200, y: 200))

        #expect(stroke.frame == CGRect(x: 8, y: 18, width: 104, height: 54), "the path as made, half its width around")
        let moved = stroke.offset(right: 5, down: 7)
        #expect(moved.frame == CGRect(x: 13, y: 25, width: 104, height: 54))
        let line = CGMutablePath()
        line.move(to: CGPoint(x: 10, y: 20))
        line.addLine(to: CGPoint(x: 110, y: 70))
        #expect(stroke.isSame(as: .stroke(RowPath(line), color: .textPrimary, width: 4, dash: [])))
        #expect(!stroke.isSame(as: moved))
        #expect(!stroke.isSame(as: .stroke(RowPath(path), color: .textPrimary, width: 4, dash: [])))
        #expect(!stroke.isSame(as: .stroke(RowPath(line), color: .danger, width: 4, dash: [])))
        #expect(!stroke.isSame(as: .stroke(RowPath(line), color: .textPrimary, width: 2, dash: [])))
        #expect(!stroke.isSame(as: .stroke(RowPath(line), color: .textPrimary, width: 4, dash: [3, 2])))

        let paint = RowPaint(
            layout: RowLayout(width: 120, height: 80, items: [stroke]), origin: .zero, hovered: nil, isHovered: false,
            selectedRanges: [:], appearance: try #require(NSAppearance(named: .aqua)), scale: 1,
            colorSpace: try #require(CGColorSpace(name: CGColorSpace.sRGB)))
        let image = try #require(RowPainter.image(of: paint, in: CGRect(x: 0, y: 0, width: 120, height: 80)))
        let pixels = try #require(Pixels(image))
        #expect(pixels.alpha(x: 60, y: 45) > 200, "drawn on its line")
        #expect(pixels.alpha(x: 60, y: 10) == 0, "nothing off its line")
    }
}
