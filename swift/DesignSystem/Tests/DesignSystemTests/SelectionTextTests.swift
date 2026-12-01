import AppKit
import Testing

@testable import DesignSystem

@Suite struct SelectionTextTests {
    private let width: CGFloat = 600

    private func message(_ markdown: String) -> RowLayout {
        MarkdownLayout(readingSize: .medium, key: "m").layout(RenderedMarkdown.render(markdown), width: width)
    }

    private func point(_ row: String, _ block: Int, _ offset: Int) -> TranscriptPoint {
        TranscriptPoint(rowID: row, block: block, offset: offset)
    }

    @Test func ordersItsEndsByRowThenTextThenOffset() throws {
        let rows = ["a", "b"]
        let index = { (id: String) in rows.firstIndex(of: id) }
        let backwards = TranscriptSelection(anchor: point("b", 0, 2), focus: point("a", 1, 5))
        let ordered = try #require(backwards.ordered(index: index))
        #expect(ordered.start == point("a", 1, 5))
        #expect(ordered.end == point("b", 0, 2))
        // A row gone from the conversation leaves no selection.
        #expect(TranscriptSelection(anchor: point("x", 0, 0), focus: point("a", 0, 0)).ordered(index: index) == nil)
    }

    @Test func copiesTheTextsOfSeveralRowsBetweenBlankLines() {
        let layouts = ["a": message("Premier.\n\nDeuxième."), "b": message("Troisième.")]
        let selection = TranscriptSelection(anchor: point("a", 0, 3), focus: point("b", 0, 5))
        let text = SelectionText.text(of: selection, rows: ["a", "b"], layout: { layouts[$0] })
        #expect(text == "mier.\n\nDeuxième.\n\nTrois")
    }

    @Test func copiesATableWithItsCellsApartByTabs() {
        let table = message("| A | B |\n| --- | --- |\n| un | deux |")
        let blocks = SelectionText.blocks(of: table)
        let selection = TranscriptSelection(
            anchor: point("t", 0, 0), focus: point("t", blocks.count - 1, blocks.last?.block.length ?? 0))
        #expect(SelectionText.text(of: selection, rows: ["t"], layout: { _ in table }) == "A\tB\nun\tdeux")
    }

    @Test func setsATableApartFromTheTextAfterIt() {
        let layout = message("| A | B |\n| --- | --- |\n| un | deux |\n\nAprès.")
        let blocks = SelectionText.blocks(of: layout)
        let selection = TranscriptSelection(
            anchor: point("t", 0, 0), focus: point("t", blocks.count - 1, blocks.last?.block.length ?? 0))
        #expect(SelectionText.text(of: selection, rows: ["t"], layout: { _ in layout }) == "A\tB\nun\tdeux\n\nAprès.")
    }

    @Test func keepsTheTabOfAnEmptyCell() {
        let table = message("| A | B | C |\n| --- | --- | --- |\n| un |  | trois |")
        let blocks = SelectionText.blocks(of: table)
        let selection = TranscriptSelection(
            anchor: point("t", 0, 0), focus: point("t", blocks.count - 1, blocks.last?.block.length ?? 0))
        #expect(SelectionText.text(of: selection, rows: ["t"], layout: { _ in table }) == "A\tB\tC\nun\t\ttrois")
    }

    @Test func copiesTheSignsOfADiffAsAUnifiedDiffWritesThem() {
        let file = FileDiff(path: "/src/a.swift", unified: "@@ -1,2 +1,2 @@\n let a = 1\n-let b = 2\n+let b = 3")
        let layout = ConversationLayouts.file(file, isExpanded: true, showsAllLines: true, width: width)
        let all = SelectionText.all(rows: ["f"], layout: { _ in layout })
        let text = all.map { SelectionText.text(of: $0, rows: ["f"], layout: { _ in layout }) } ?? ""
        #expect(text.hasSuffix(" let a = 1\n-let b = 2\n+let b = 3"), "\(text)")
    }

    @Test func copiesTheWholeCodeOfAFoldedBlock() throws {
        let lines = (1...40).map { "let value\($0) = \($0)" }
        let code = message("```swift\n" + lines.joined(separator: "\n") + "\n```")
        let blocks = SelectionText.blocks(of: code)
        let shown = try #require(blocks.first)
        #expect(shown.block.text.string.split(separator: "\n").count < lines.count, "the block is folded")
        let whole = TranscriptSelection(anchor: point("c", 0, 0), focus: point("c", 0, shown.block.length))
        #expect(SelectionText.text(of: whole, rows: ["c"], layout: { _ in code }) == lines.joined(separator: "\n"))
        // A selection within the first lines copies what it holds alone.
        let part = TranscriptSelection(anchor: point("c", 0, 0), focus: point("c", 0, 14))
        #expect(SelectionText.text(of: part, rows: ["c"], layout: { _ in code }) == "let value1 = 1")
    }

    @Test func leavesOutTheLabelsOfARow() {
        let code = message("```swift\nlet x = 1\n```")
        // "swift" and "Copier" stay out: the code alone is selected.
        #expect(SelectionText.blocks(of: code).map(\.block.text.string) == ["let x = 1"])
    }

    @Test func drawsTheRangesOfEachTextOfARow() {
        let layout = message("Premier.\n\nDeuxième.\n\nTroisième.")
        let selection = TranscriptSelection(anchor: point("a", 0, 3), focus: point("a", 2, 4))
        let ranges = SelectionText.ranges(of: selection, row: "a", at: 0, layout: layout, rowIndex: { _ in 0 })
        #expect(ranges[0] == NSRange(location: 3, length: 5))
        #expect(ranges[1] == NSRange(location: 0, length: 9))
        #expect(ranges[2] == NSRange(location: 0, length: 4))
    }

    @Test func findsTheTextUnderAPointOrTheNearest() throws {
        let layout = message("Premier.\n\nDeuxième.")
        let blocks = SelectionText.blocks(of: layout)
        let second = try #require(blocks.last)
        let inSecond = try #require(
            SelectionText.point(in: layout, at: CGPoint(x: 0, y: second.origin.y + 2)))
        #expect(inSecond.block == 1)
        #expect(inSecond.offset == 0)
        let below = try #require(SelectionText.point(in: layout, at: CGPoint(x: 10, y: layout.height + 50)))
        #expect(below.block == 1)
        #expect(below.offset == second.block.length)
        let above = try #require(SelectionText.point(in: layout, at: CGPoint(x: 10, y: -20)))
        #expect(above.block == 0)
        #expect(above.offset == 0)
    }

    @Test func selectsEveryTextOfTheRowsHoldingOne() throws {
        let layouts = ["a": message("Un."), "tools": RowLayout(width: width, height: 20), "b": message("Deux.")]
        let all = try #require(SelectionText.all(rows: ["a", "tools", "b"], layout: { layouts[$0] }))
        #expect(all.anchor == point("a", 0, 0))
        #expect(all.focus == point("b", 0, 5))
        #expect(SelectionText.text(of: all, rows: ["a", "tools", "b"], layout: { layouts[$0] }) == "Un.\n\nDeux.")
    }
}
