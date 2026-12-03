import AppKit
import Testing

@testable import DesignSystem

/// The lines of a block of tools: grey, set apart from the text around them, a long block ending on
/// the line that folds it.
@Suite struct ToolLinesLayoutTests {
    private let width: CGFloat = 600

    private func texts(_ layout: RowLayout) -> [String] {
        layout.texts.map(\.block.text.string)
    }

    private func toolLine(_ id: String, _ content: ToolRowContent) -> ConversationLayouts.ToolLine {
        ConversationLayouts.ToolLine(id: id, content: content, isOpen: false, detailHeight: 0)
    }

    private func symbols(_ layout: RowLayout) -> [Symbol] {
        layout.items.compactMap { item in
            if case .symbol(let symbol, _, _, _, _) = item { symbol } else { nil }
        }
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

    @Test func aFoldLineEndsTheBlockAndTogglesIt() throws {
        let lines = (0..<3).map { toolLine("\($0)", ToolRowContent(kind: .read, subject: "f\($0).swift")) }
        let folded = ConversationLayouts.tools(
            lines, fold: ToolFold(label: "2 more actions", isUnfolded: false), width: width)
        let hit = try #require(folded.hits.last)
        #expect(hit.action == .command(ConversationLayouts.toggleToolFoldCommand))
        #expect(hit.isExpanded == false)
        #expect(hit.label == "2 more actions")
        #expect(hit.frame.minY > (folded.hits.dropLast().last?.frame.maxY ?? 0))
        #expect(texts(folded).last == "2 more actions")
        #expect(symbols(folded).last == .chevronDown)
        // The label stands in the column of the subjects above, past the slot of their icons.
        let subject = try #require(folded.texts.first?.origin.x)
        #expect(folded.texts.last?.origin.x == subject)
        let unfolded = ConversationLayouts.tools(
            lines, fold: ToolFold(label: "Show less", isUnfolded: true), width: width)
        #expect(unfolded.hits.last?.isExpanded == true)
        #expect(symbols(unfolded).last == .chevronUp)
    }

    @Test func aFoldLineNamesTheActionRunningAmongThoseItHides() {
        let fold = ToolFold(
            label: "5 more actions", isUnfolded: false, subject: "npm test", mono: true, result: .running)
        let layout = ConversationLayouts.tools([], fold: fold, width: width)
        #expect(texts(layout).contains("· npm test"))
        #expect(layout.items.contains { if case .spinner = $0 { true } else { false } })
        let failed = ConversationLayouts.tools(
            [], fold: ToolFold(label: "5 more actions", isUnfolded: false, result: .failed), width: width)
        #expect(symbols(failed).contains(.failed))
    }
}
