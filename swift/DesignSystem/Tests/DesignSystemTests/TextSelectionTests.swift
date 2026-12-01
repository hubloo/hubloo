import CoreGraphics
import Foundation
import Testing

@testable import DesignSystem

@Suite struct TextSelectionTests {
    /// A conversation as the chat lays it out: an answer of a heading, a paragraph, a table and a
    /// block of code in row 3, a question in row 4, and its first paragraph in row 5.
    private let fragments = [
        SelectionFragment(path: [3, 0], joiner: .block, text: "Résumé"),
        SelectionFragment(path: [3, 1], joiner: .block, text: "Les routes sont protégées."),
        SelectionFragment(path: [3, 2, 0, 0], joiner: .block, text: "Fichier"),
        SelectionFragment(path: [3, 2, 0, 1], joiner: .cell, text: "Lignes"),
        SelectionFragment(path: [3, 2, 1, 0], joiner: .line, text: "auth.ts"),
        SelectionFragment(path: [3, 2, 1, 1], joiner: .cell, text: "42"),
        SelectionFragment(path: [3, 3], joiner: .block, text: "let a = 1\nlet b = 2"),
        SelectionFragment(path: [4], joiner: .block, text: "Et les tests ?"),
        SelectionFragment(path: [5, 0], joiner: .block, text: "Ils passent tous."),
    ]

    @Test func aSelectionFromAHeadingToTheNextMessageCopiesEveryBlockBetween() {
        let selection = TextSelection(
            anchor: SelectionPoint(path: [3, 0], offset: 2), focus: SelectionPoint(path: [5, 0], offset: 3))
        #expect(
            selection.copiedText(of: fragments.shuffled()) == """
                sumé

                Les routes sont protégées.

                Fichier\tLignes
                auth.ts\t42

                let a = 1
                let b = 2

                Et les tests ?

                Ils
                """)
    }

    @Test func aSelectionDraggedUpwardsCopiesTheSameText() {
        let down = TextSelection(
            anchor: SelectionPoint(path: [3, 1], offset: 4), focus: SelectionPoint(path: [3, 2, 1, 0], offset: 4))
        let upwards = TextSelection(anchor: down.focus, focus: down.anchor)
        #expect(upwards.copiedText(of: fragments) == down.copiedText(of: fragments))
        #expect(down.copiedText(of: fragments) == "routes sont protégées.\n\nFichier\tLignes\nauth")
    }

    @Test func aSelectionInsideOneTextCopiesItsCharactersAlone() {
        let selection = TextSelection(
            anchor: SelectionPoint(path: [3, 3], offset: 4), focus: SelectionPoint(path: [3, 3], offset: 15))
        #expect(selection.copiedText(of: fragments) == "a = 1\nlet b")
    }

    @Test func aSelectionStartingAtTheEndOfATextSkipsItsJoiner() {
        let selection = TextSelection(
            anchor: SelectionPoint(path: [4], offset: 14), focus: SelectionPoint(path: [5, 0], offset: 3))
        #expect(selection.copiedText(of: fragments) == "Ils")
    }

    @Test func anEmptySelectionCopiesNothing() {
        let point = SelectionPoint(path: [3, 1], offset: 4)
        #expect(TextSelection(at: point).copiedText(of: fragments).isEmpty)
        #expect(TextSelection(at: point).range(in: [3, 1], length: 26) == nil)
    }

    @Test func eachTextKnowsItsPartOfTheSelection() {
        let selection = TextSelection(
            anchor: SelectionPoint(path: [3, 2, 1, 0], offset: 3), focus: SelectionPoint(path: [3, 1], offset: 4))
        #expect(selection.range(in: [3, 0], length: 6) == nil)
        #expect(selection.range(in: [3, 1], length: 26) == NSRange(location: 4, length: 22))
        #expect(selection.range(in: [3, 2, 0, 1], length: 6) == NSRange(location: 0, length: 6))
        #expect(selection.range(in: [3, 2, 1, 0], length: 7) == NSRange(location: 0, length: 3))
        #expect(selection.range(in: [3, 2, 1, 1], length: 2) == nil)
    }

    @Test func pathsReadInTheOrderOfTheDocument() {
        #expect(SelectionPoint(path: [3, 2, 1, 1], offset: 0) < SelectionPoint(path: [3, 3], offset: 0))
        #expect(SelectionPoint(path: [3, 10], offset: 0) > SelectionPoint(path: [3, 9, 5], offset: 9))
        #expect(SelectionPoint(path: [4], offset: 0) > SelectionPoint(path: [3, 3], offset: 99))
    }

    @Test func aDragFindsTheTextUnderTheClosestOnItsLineOrTheNextBelow() {
        let frames: [(path: [Int], frame: CGRect)] = [
            ([0], CGRect(x: 0, y: 0, width: 300, height: 20)),
            ([1, 0], CGRect(x: 0, y: 40, width: 100, height: 20)),
            ([1, 1], CGRect(x: 100, y: 40, width: 100, height: 20)),
            ([2], CGRect(x: 0, y: 80, width: 300, height: 20)),
        ]
        #expect(SelectionHit.pick(CGPoint(x: 10, y: 10), in: frames) == .inside([0]))
        #expect(SelectionHit.pick(CGPoint(x: 250, y: 50), in: frames) == .inside([1, 1]))
        #expect(SelectionHit.pick(CGPoint(x: 50, y: 30), in: frames) == .start([1, 0]))
        #expect(SelectionHit.pick(CGPoint(x: 50, y: 200), in: frames) == .end([2]))
        #expect(SelectionHit.pick(.zero, in: []) == nil)
    }

    @Test func aNarrowTableWidensItsColumnsInProportion() {
        let widths = TableLayout.widths(ideals: [50, 100, 40, 80], columns: 2, minWidth: 300)
        #expect(widths == [100, 200])
    }

    @Test func aWideTableKeepsItsColumnsAndScrolls() {
        let widths = TableLayout.widths(ideals: [250, 100, 40, 180.5], columns: 2, minWidth: 300)
        #expect(widths == [250, 181])
    }
}
