import SwiftUI
import Testing

@testable import DesignSystem

@Suite struct SyntaxHighlighterTests {
    private func kinds(_ code: String, _ language: String?) -> [(String, SyntaxKind)] {
        let scalars = Array(code.unicodeScalars)
        return SyntaxHighlighter.spans(in: code, language: language).map { span in
            (String(String.UnicodeScalarView(scalars[span.range])), span.kind)
        }
    }

    @Test func colorsKeywordsStringsNumbersAndComments() {
        let result = kinds("let max = 5 // five\nreturn \"ok\"", "swift")
        #expect(result.map(\.0) == ["let", "5", "// five", "return", "\"ok\""])
        #expect(result.map(\.1) == [.keyword, .number, .comment, .keyword, .string])
    }

    @Test func colorsTypeNamesInLanguagesThatHaveThem() {
        #expect(kinds("let a: String", "swift").map(\.1) == [.keyword, .type])
        #expect(kinds("echo Hello", "sh").map(\.1) == [.keyword])
    }

    @Test func readsBlockCommentsOverLinesAndEscapedQuotes() {
        let result = kinds("/* a\nb */ \"x\\\"y\"", "ts")
        #expect(result.map(\.0) == ["/* a", "b */", "\"x\\\"y\""])
        #expect(result.map(\.1) == [.comment, .comment, .string])
    }

    @Test func aHashIsACommentInShellOnly() {
        #expect(kinds("# note", "sh").map(\.1) == [.comment])
        #expect(kinds("# note", nil).isEmpty)
    }

    @Test func anOpenStringStopsAtTheEndOfItsLine() {
        let result = kinds("\"open\nlet", "swift")
        #expect(result.map(\.0) == ["\"open", "let"])
    }

    @Test func aDigitInsideANameIsNotANumber() {
        #expect(kinds("var x2 = 3", "swift").map(\.0) == ["var", "3"])
    }

    @Test func aSnippetColorsItsCode() {
        #expect(CodeSnippet("let a = 1", language: "swift").spans.map(\.kind) == [.keyword, .number])
    }

    @Test func layingTheColorsKeepsTheText() {
        let code = "let é = \"ü\" // ☕️"
        let spans = SyntaxHighlighter.spans(in: code, language: "swift")
        #expect(String(SyntaxSpan.attributed(code, spans: spans) { _ in .clear }.characters) == code)
    }

    @Test func aFoldedTextCutsTheRunsPastItsEnd() {
        let code = "let a\n\"long string\""
        let spans = SyntaxHighlighter.spans(in: code, language: "swift")
        #expect(String(SyntaxSpan.attributed("let a\n\"lo", spans: spans) { _ in .clear }.characters) == "let a\n\"lo")
    }
}

@Suite struct QuestionDockTests {
    @Test func aSingleChoiceReplacesTheOtherAndAMultipleOneToggles() {
        #expect(QuestionDock.choosing(1, in: [0], multiSelect: false) == [1])
        #expect(QuestionDock.choosing(1, in: [0], multiSelect: true) == [0, 1])
        #expect(QuestionDock.choosing(0, in: [0, 1], multiSelect: true) == [1])
        #expect(QuestionDock.choosing(0, in: [0], multiSelect: false).isEmpty)
    }
}
