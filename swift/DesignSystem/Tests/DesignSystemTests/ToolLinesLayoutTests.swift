import AppKit
import Testing

@testable import DesignSystem

/// The lines of a block of tools: grey, set apart from the text around them.
@Suite struct ToolLinesLayoutTests {
    private let width: CGFloat = 600

    private func texts(_ layout: RowLayout) -> [String] {
        layout.texts.map(\.block.text.string)
    }

    private func toolLine(_ id: String, _ content: ToolRowContent) -> ConversationLayouts.ToolLine {
        ConversationLayouts.ToolLine(id: id, content: content, isOpen: false, detailHeight: 0)
    }

    @Test func aToolLineIsGreySoTheTextOfTheAgentStandsApart() {
        let lines = [
            toolLine("a", ToolRowContent(kind: .skill, verb: "Skill", subject: "review")),
            toolLine("b", ToolRowContent(kind: .search, subject: "authenticate", count: "14", mono: true)),
        ]
        let layout = ConversationLayouts.tools(lines, width: width)
        let colors = layout.texts.map {
            $0.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        }
        #expect(colors.count == 4)
        #expect(colors.allSatisfy { $0 == NativeColor.textSecondary.nsColor })
    }

    @Test func aBlockOfToolsKeepsRoomAboveAndBelow() throws {
        let layout = ConversationLayouts.tools(
            [toolLine("a", ToolRowContent(kind: .read, subject: "a.swift"))], width: width)
        let line = try #require(layout.hits.first?.frame)
        #expect(line.minY == Spacing.xs)
        #expect(layout.height == line.maxY + Spacing.xs)
    }
}
