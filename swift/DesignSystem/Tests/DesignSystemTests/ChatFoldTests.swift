import Foundation
import Testing

@testable import DesignSystem

@Suite struct ChatFoldTests {
    private let lines = (1...20).map { "line \($0)" }

    @Test func aFoldedOutputShowsItsLastLines() {
        let shown = LongOutput.shown(lines, tailCount: 8, isExpanded: false)
        #expect(Array(shown) == Array(lines.suffix(8)))
    }

    @Test func anUnfoldedOutputShowsEveryLine() {
        #expect(LongOutput.shown(lines, tailCount: 8, isExpanded: true).count == 20)
    }

    @Test func anOutputOffersEverythingOnlyWhenItCanShowIt() {
        #expect(LongOutput.canShowAll(lineCount: 20, totalCount: 20, canFetch: false))
        #expect(!LongOutput.canShowAll(lineCount: 20, totalCount: 1240, canFetch: false))
        #expect(LongOutput.canShowAll(lineCount: 20, totalCount: 1240, canFetch: true))
    }

    @Test func aLongSnippetIsCutAfterItsVisibleLines() {
        let code = (1...9).map { "line \($0)" }.joined(separator: "\n")
        let snippet = CodeSnippet(code)
        #expect(snippet.lineCount == 9)
        #expect(snippet.isFoldable)
        #expect(snippet.foldedCode.split(separator: "\n").count == CodeSnippet.visibleLineCount + 1)
    }

    @Test func aShortSnippetIsNotCut() {
        let snippet = CodeSnippet("make test")
        #expect(!snippet.isFoldable)
        #expect(snippet.foldedCode == "make test")
    }

    @Test func aLongDiffShowsItsFirstLinesUntilAsked() {
        #expect(FileCard.shownLineCount(50, showsAll: false) == FileCard.visibleLineCount)
        #expect(FileCard.shownLineCount(50, showsAll: true) == 50)
        #expect(FileCard.shownLineCount(3, showsAll: false) == 3)
    }

    @Test func aCutContentOffersItsLinesThenToFoldAgain() {
        let english = Locale(identifier: "en")
        let french = Locale(identifier: "fr")
        #expect(ContentFold.title(lineCount: 42, isExpanded: false, locale: english) == "Show all 42 lines")
        #expect(ContentFold.title(lineCount: 42, isExpanded: true, locale: english) == "Show less")
        #expect(ContentFold.title(lineCount: 42, isExpanded: false, locale: french) == "Voir les 42 lignes")
        #expect(ContentFold.title(lineCount: 42, isExpanded: true, locale: french) == "Réduire")
    }

    @Test func invalidMarkdownIsKeptAsWritten() {
        #expect(String(InlineMarkdown.parse("a `code` b").characters) == "a code b")
        #expect(String(InlineMarkdown.parse("a [b").characters) == "a [b")
    }
}
