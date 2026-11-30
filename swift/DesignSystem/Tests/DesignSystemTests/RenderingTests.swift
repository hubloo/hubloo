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

    @Test func readsBlockCommentsAndEscapedQuotes() {
        let result = kinds("/* a\nb */ \"x\\\"y\"", "ts")
        #expect(result.map(\.0) == ["/* a\nb */", "\"x\\\"y\""])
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

@Suite struct RenderedMarkdownTests {
    private func describe(_ markdown: String) -> [String] {
        RenderedMarkdown.render(markdown).blocks.map { block in
            switch block {
            case .text(let text): "text:" + String(text.characters)
            case .code(let code): "code(\(code.language ?? "")):" + code.code
            }
        }
    }

    @Test func cutsTheTextAroundItsFencedCode() {
        let blocks = describe("Avant `x`\n```ts\nlet a = 1\n```\nAprès")
        #expect(blocks == ["text:Avant x", "code(ts):let a = 1", "text:Après"])
    }

    @Test func codeStillBeingWrittenIsLeftPlain() {
        guard case .code(let snippet) = RenderedMarkdown.render("```swift\nlet a", isComplete: false).blocks.first
        else {
            Issue.record("no code")
            return
        }
        #expect(snippet.spans.isEmpty)
        guard case .code(let done) = RenderedMarkdown.render("```swift\nlet a").blocks.first else { return }
        #expect(!done.spans.isEmpty)
    }

    @Test func aFenceStillOpenHoldsTheCodeSoFar() {
        #expect(describe("Voici\n```sh\nmake") == ["text:Voici", "code(sh):make"])
    }

    @Test func headingsAndBulletsReadAsTextLines() {
        #expect(describe("## Titre\n- un\n  * deux") == ["text:Titre\n• un\n  • deux"])
    }

    @Test func blankTextMakesNoBlock() {
        #expect(describe("\n\n").isEmpty)
        #expect(describe("```\n```") == ["code():"])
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
