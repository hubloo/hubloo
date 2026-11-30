import DesignSystem
import Kit
import Testing

@testable import ModuleViews

/// When the tiles of a stack are drawn on its line rather than as boxes.
@Suite struct ModuleInlineTilesTests {
    @Test func drawsTheContextOnOneLineBesideItsBar() throws {
        let context = try #require(
            ModuleNode(
                ProtoView.hStack(
                    divided: true,
                    [ProtoView.progressRow("Contexte", 0.42), ProtoView.tile("Durée", "12", unit: "min")])))
        guard case .hStack(let stack) = context else {
            Issue.record("not a stack: \(context)")
            return
        }
        #expect(stack.drawsTilesInline)
    }

    @Test func drawsTilesAloneAsBoxes() throws {
        let tiles = try #require(
            ModuleNode(ProtoView.hStack([ProtoView.tile("Durée", "12", unit: "min"), ProtoView.tile("Coût", "0,84")])))
        guard case .hStack(let stack) = tiles else {
            Issue.record("not a stack: \(tiles)")
            return
        }
        #expect(!stack.drawsTilesInline)
    }

    @Test func drawsATileInlineBesideARow() throws {
        let stack = try #require(
            ModuleNode(
                ProtoView.hStack([ProtoView.row { $0.text = "main" }, ProtoView.tile("Durée", "12", unit: "min")])))
        guard case .hStack(let stack) = stack else {
            Issue.record("not a stack: \(stack)")
            return
        }
        #expect(stack.drawsTilesInline)
    }

    @Test func drawsNothingInlineWithoutATileOrAProgressRow() throws {
        let rows = try #require(
            ModuleNode(
                ProtoView.hStack(divided: true, [ProtoView.row { $0.text = "main" }, ProtoView.status(.running)])))
        guard case .hStack(let stack) = rows else {
            Issue.record("not a stack: \(rows)")
            return
        }
        #expect(!stack.drawsTilesInline)
    }
}
