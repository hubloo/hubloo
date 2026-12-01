import AppKit
import Testing

@testable import DesignSystem

/// What a row draws again when its layout changes: every item that changed, wherever it stands in
/// the row and whatever its order among the items, down to the bottom of the bands, whatever height
/// the row has yet.
@MainActor
@Suite struct RowRedrawTests {
    private let width: CGFloat = 640

    nonisolated static let documents = [
        "Intro paragraph.\n\n```go\nfunc main() {\n\tprintln(\"hi\")\n}\n```\n\nAfter the code.",
        "# Title\n\n| Name | Value |\n| --- | --- |\n| a | 1 |\n| b | 2 |\n\nThe table above.",
        "- one\n- two\n  - nested\n\n> quoted text\n\n1. first\n2. second",
        "Text with `inline code` and **bold**.\n\n```swift\nlet x = 1\nlet y = 2\n```\n\n## Heading\n\nMore.",
        (1...30).map { "Line \($0) of a long answer with [a link](https://example.com/\($0))." }.joined(
            separator: "\n\n"),
        "```diff\n- old\n+ new\n```\n\n| A | B | C |\n| - | - | - |\n| 1 | 2 | 3 |",
    ]

    private func layout(_ markdown: String, rendered: Bool) -> RowLayout {
        let content =
            rendered
            ? RenderedMarkdown.render(markdown) : RenderedMarkdown(blocks: [.paragraph(AttributedString(markdown))])
        return MarkdownLayout(readingSize: .medium, key: "m").layout(content, width: width)
    }

    /// The top of the items that changed between two layouts, as the row must draw them again.
    private func neededTop(_ old: RowLayout, _ new: RowLayout) -> CGFloat? {
        let common = min(old.items.count, new.items.count)
        var tops: [CGFloat] = []
        for index in 0..<max(old.items.count, new.items.count) {
            if index < common, old.items[index].isSame(as: new.items[index]) { continue }
            if index < old.items.count { tops.append(old.items[index].frame.minY) }
            if index < new.items.count { tops.append(new.items[index].frame.minY) }
        }
        return tops.min()
    }

    /// Whether a band was marked for drawing over the whole of its top part, down to height.
    private func covered(_ band: RowBand, from top: CGFloat = 0, upTo height: CGFloat) -> Bool {
        let wanted = CGRect(x: 0, y: top, width: band.bounds.width, height: min(height, band.bounds.height) - top)
        return band.marked.contains(wanted)
    }

    @Test(arguments: documents)
    func theTextRenderedAfterItsPlaceholderDrawsAgainWhereverItChanged(markdown: String) {
        let placeholder = layout(markdown, rendered: false)
        let rendered = layout(markdown, rendered: true)
        guard let needed = neededTop(placeholder, rendered) else { return }
        let top = RowCanvas.changedTop(from: placeholder, to: rendered) ?? .greatestFiniteMagnitude
        #expect(top <= needed)
    }

    @Test(arguments: documents)
    func theTextWrittenFurtherDrawsAgainWhereverItChanged(markdown: String) {
        // The answer as it streams: half of it, then all of it, the blocks kept reused.
        let memo = MarkdownMemoLayout()
        let half = String(markdown.prefix(markdown.count / 2))
        let before = MarkdownLayout(readingSize: .medium, key: "m").layout(
            .render(half, isComplete: false), width: width, memo: memo)
        let after = MarkdownLayout(readingSize: .medium, key: "m").layout(
            .render(markdown, isComplete: false), width: width, memo: memo)
        guard let needed = neededTop(before, after) else { return }
        let top = RowCanvas.changedTop(from: before, to: after) ?? .greatestFiniteMagnitude
        #expect(top <= needed)
    }

    @Test func theMarkerOfAListItemDrawnAfterItsContentDrawsAgain() throws {
        // A list lays out the content of an item, then its marker on the baseline of its first
        // line: a change to the second paragraph of a task and to its box comes first in the
        // paragraph, below the box.
        let list = MarkdownLayout(readingSize: .medium, key: "m").layout(
            .render("- [ ] Check the inbox.\n\n  Then the outbox, which takes longer."), width: width)
        let texts = list.items.indices.filter { if case .text = list.items[$0] { true } else { false } }
        let second = try #require(texts.dropFirst().first)
        let box = try #require(
            list.items.indices.first { if case .symbol = list.items[$0] { true } else { false } })
        #expect(box > second, "the box comes after the content")
        #expect(list.items[box].frame.minY < list.items[second].frame.minY, "and stands above the paragraph")
        var checked = list
        guard case .text(let block, let origin, let clip) = list.items[second],
            case .symbol(_, let frame, let size, _, let rotation) = list.items[box]
        else { return }
        checked.items[second] = .text(
            TextBlock(NSAttributedString(string: block.text.string + " Done."), width: block.size.width),
            origin: origin, clip: clip)
        checked.items[box] = .symbol(.taskDone, frame: frame, size: size, color: .accentText, rotation: rotation)
        let top = try #require(RowCanvas.changedTop(from: list, to: checked))
        #expect(top <= list.items[box].frame.minY)
    }

    @Test func actionsShownUnderThePointerThatChangeDrawAgain() {
        var old = RowLayout(width: width, height: 100)
        old.hoverItems = [.fill(CGRect(x: 0, y: 0, width: 20, height: 20), radius: 0, color: .fill)]
        var new = old
        new.hoverItems = [.fill(CGRect(x: 40, y: 0, width: 20, height: 20), radius: 0, color: .fill)]
        #expect(RowCanvas.changedTop(from: old, to: new) != nil)
    }

    /// As the conversation lays a row out in the background: the canvas, still at the height
    /// estimated for its row, takes the layout, then grows to its height.
    @Test func aRowLaidOutTallerThanItsEstimateDrawsAllItsText() throws {
        let markdown = (1...12).map { "Paragraph \($0) of the answer." }.joined(separator: "\n\n")
        let laid = MarkdownLayout(readingSize: .medium, key: "m").layout(.render(markdown), width: width)
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: width, height: 20 + Spacing.l))
        canvas.rowLayout = .empty(width: width)
        canvas.reach = CGRect(x: 0, y: 0, width: width, height: 4000)
        canvas.layout()
        let band = try #require(canvas.subviews.compactMap { $0 as? RowBand }.first)
        band.display()
        canvas.rowLayout = laid
        canvas.frame.size.height = laid.height + Spacing.l
        canvas.layout()
        #expect(covered(band, upTo: laid.height), "the text below the estimate draws")
    }

    /// The same, when what changed starts below the bottom the canvas still has.
    @Test func aChangeBelowTheStaleBottomOfTheCanvasDraws() throws {
        let markdown = (1...4).map { "Paragraph \($0) of the answer." }.joined(separator: "\n\n")
        let memo = MarkdownMemoLayout()
        let before = MarkdownLayout(readingSize: .medium, key: "m").layout(.render(markdown), width: width, memo: memo)
        let after = MarkdownLayout(readingSize: .medium, key: "m").layout(
            .render(markdown + "\n\n" + markdown), width: width, memo: memo)
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: width, height: 30))
        canvas.rowLayout = before
        canvas.reach = CGRect(x: 0, y: 0, width: width, height: 4000)
        canvas.layout()
        let band = try #require(canvas.subviews.compactMap { $0 as? RowBand }.first)
        band.display()
        let top = try #require(RowCanvas.changedTop(from: before, to: after))
        #expect(top >= 30, "the change starts below the bottom the canvas has")
        canvas.rowLayout = after
        canvas.frame.size.height = after.height + Spacing.l
        canvas.layout()
        #expect(covered(band, from: top, upTo: after.height), "the change draws")
    }
}
