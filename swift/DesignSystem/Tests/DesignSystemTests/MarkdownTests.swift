import Foundation
import Testing

@testable import DesignSystem

/// A block written as a short line, to compare whole documents at a glance.
private func describe(_ block: MarkdownBlock) -> String {
    func text(_ string: AttributedString) -> String { String(string.characters) }
    switch block {
    case .paragraph(let string): return "p:" + text(string)
    case .heading(let level, let string): return "h\(level):" + text(string)
    case .code(let snippet): return "code(\(snippet.language ?? "")):" + snippet.code
    case .quote(let blocks): return "quote[" + blocks.map(describe).joined(separator: ", ") + "]"
    case .rule: return "rule"
    case .list(let list):
        let items = list.items.map { item in
            let box = item.isChecked.map { $0 ? "[x] " : "[ ] " } ?? ""
            return box + item.blocks.map(describe).joined(separator: ", ")
        }
        return (list.start.map { "ol\($0)" } ?? "ul") + "[" + items.joined(separator: "; ") + "]"
    case .table(let table):
        let alignments = table.alignments.map { alignment in
            switch alignment {
            case .leading: "l"
            case .center: "c"
            case .trailing: "r"
            }
        }
        let rows = [table.header] + table.rows
        return "table(\(alignments.joined())):"
            + rows.map { $0.map(text).joined(separator: "|") }.joined(separator: "/")
    }
}

private func describe(_ markdown: String, isComplete: Bool = true) -> [String] {
    RenderedMarkdown.render(markdown, isComplete: isComplete).blocks.map(describe)
}

/// The kind of a block and of the blocks it holds, which a view follows: a block keeping its kind
/// keeps its view.
private func shape(_ block: MarkdownBlock) -> String {
    switch block {
    case .paragraph: "p"
    case .heading(let level, _): "h\(level)"
    case .code: "code"
    case .quote(let blocks): "quote(" + blocks.map(shape).joined(separator: ",") + ")"
    case .rule: "rule"
    case .list(let list):
        "list(" + list.items.map { $0.blocks.map(shape).joined(separator: ",") }.joined(separator: ";") + ")"
    case .table: "table"
    }
}

/// Cuts a text where a model cuts its tokens, roughly: words, numbers with their dot, runs of one
/// punctuation mark, and each space or line break.
func tokens(_ text: String) -> [String] {
    var tokens: [String] = []
    var current = ""
    func flush() {
        if !current.isEmpty { tokens.append(current) }
        current = ""
    }
    for character in text {
        let last = current.last
        let continues: Bool =
            if let last {
                (last.isLetter && character.isLetter) || (last.isNumber && (character.isNumber || character == "."))
                    || (!last.isLetter && !last.isNumber && !last.isWhitespace && character == last)
            } else {
                false
            }
        if !continues { flush() }
        current.append(character)
    }
    flush()
    return tokens
}

@Suite struct MarkdownBlockTests {
    @Test func readsHeadingsParagraphsAndRules() {
        #expect(
            describe("# Titre\nUn paragraphe\nsur deux lignes\n\n---\n### Fin ###")
                == ["h1:Titre", "p:Un paragraphe\nsur deux lignes", "rule", "h3:Fin"])
        #expect(describe("Titre\n===\n\nSous-titre\n---") == ["h1:Titre", "h2:Sous-titre"])
        #expect(describe("#hashtag") == ["p:#hashtag"])
        #expect(describe("\n\n").isEmpty)
    }

    @Test func parsesTheInlineMarks() throws {
        let blocks = RenderedMarkdown.render("**gras** *italique* ~~barré~~ `code` [lien](https://a.b)").blocks
        guard case .paragraph(let text) = blocks.first else {
            Issue.record("no paragraph")
            return
        }
        #expect(String(text.characters) == "gras italique barré code lien")
        let intents = text.runs.compactMap(\.inlinePresentationIntent)
        #expect(intents.contains(.stronglyEmphasized))
        #expect(intents.contains(.emphasized))
        #expect(intents.contains(.strikethrough))
        #expect(intents.contains(.code))
        #expect(text.runs.compactMap(\.link) == [try #require(URL(string: "https://a.b"))])
    }

    @Test func aBareAddressInTheTextOfALinkIsText() {
        let text = InlineMarkdown.parse("[voir https://x.com/a](https://x.com/b) et [https://x.com/c]")
        #expect(text.runs.compactMap(\.link).map(\.absoluteString) == ["https://x.com/b"])
        #expect(String(text.characters) == "voir https://x.com/a et [https://x.com/c]")
    }

    @Test func onlyWebAndMailLinksOpen() {
        let text = InlineMarkdown.parse(
            "[a](file:///etc/passwd) [b](ssh://h) [c](x-apple.systempreferences:x) [d](javascript:alert(1)) "
                + "[e](https://a.b) [f](mailto:a@b.c)")
        #expect(text.runs.compactMap(\.link).map(\.absoluteString) == ["https://a.b", "mailto:a@b.c"])
        #expect(String(text.characters) == "a b c d e f")
    }

    @Test func aBracketJustOpenedWaitsForItsText() {
        #expect(String(InlineMarkdown.parse("Voir [", isComplete: false).characters) == "Voir ")
        #expect(String(InlineMarkdown.parse("Voir `[", isComplete: false).characters) == "Voir [")
        #expect(String(InlineMarkdown.parse("Voir [", isComplete: true).characters) == "Voir [")
    }

    @Test func linksABareWebAddress() {
        let text = InlineMarkdown.parse("Voir https://github.com/hubloo/hubloo/pull/1. Et `https://pas.un.lien`.")
        #expect(text.runs.compactMap(\.link).map(\.absoluteString) == ["https://github.com/hubloo/hubloo/pull/1"])
        #expect(String(text.characters) == "Voir https://github.com/hubloo/hubloo/pull/1. Et https://pas.un.lien.")
    }

    @Test func invalidMarkdownIsKeptAsWritten() {
        #expect(String(InlineMarkdown.parse("a [b").characters) == "a [b")
        #expect(String(InlineMarkdown.parse("2 * 3 = 6, snake_case_name").characters) == "2 * 3 = 6, snake_case_name")
    }

    @Test func readsTablesWithTheirAlignments() {
        let table = """
            | Fichier | Rôle | Lignes |
            |:--------|:----:|-------:|
            | `auth.ts` | **middleware** | 42 |
            | `a\\|b` | routes |
            """
        #expect(describe(table) == ["table(lcr):Fichier|Rôle|Lignes/auth.ts|middleware|42/a|b|routes|"])
        #expect(describe("a | b\n--|--\n1 | 2") == ["table(ll):a|b/1|2"])
    }

    @Test func aRowOfPipesWithoutItsDelimiterIsAParagraph() {
        #expect(describe("| Fichier | Rôle |\n| a | b |") == ["p:| Fichier | Rôle |\n| a | b |"])
        #expect(describe("| a | b |\n|---|") == ["p:| a | b |\n|---|"])
    }

    @Test func aTableEndsAtABlankLineOrAnotherBlock() {
        #expect(describe("| a |\n|---|\n| 1 |\n# Titre") == ["table(l):a/1", "h1:Titre"])
        #expect(describe("Avant\n| a |\n|---|\n| 1 |\n\nAprès") == ["p:Avant", "table(l):a/1", "p:Après"])
    }

    @Test func nestsListsByTheirIndent() {
        let markdown = """
            1. un
               - sous un
                 suite
            2. deux
              * sous deux, indenté de deux
            3. trois
            """
        #expect(
            describe(markdown) == [
                "ol1[p:un, ul[p:sous un\nsuite]; p:deux, ul[p:sous deux, indenté de deux]; p:trois]"
            ])
        #expect(describe("3) trois\n4) quatre") == ["ol3[p:trois; p:quatre]"])
        #expect(describe("- a\n\n- b") == ["ul[p:a; p:b]"])
        #expect(describe("- a\n+ b") == ["ul[p:a]", "ul[p:b]"])
    }

    @Test func aListItemHoldsItsBlocks() {
        let markdown = "- étape\n\n  ```sh\n  make test\n  ```\n- suite\nparesseuse"
        #expect(describe(markdown) == ["ul[p:étape, code(sh):make test; p:suite\nparesseuse]"])
    }

    @Test func readsTaskLists() {
        #expect(
            describe("- [x] fait\n- [ ] à faire\n- [X]\n- [lien](https://a.b)") == [
                "ul[[x] p:fait; [ ] p:à faire; [x] ; p:lien]"
            ])
    }

    @Test func readsQuotes() {
        #expect(
            describe("> une citation\nparesseuse\n> - un point\n\nFin") == [
                "quote[p:une citation\nparesseuse, ul[p:un point]]", "p:Fin",
            ])
    }

    @Test func readsFencedCode() {
        #expect(describe("Avant `x`\n```ts\nlet a = 1\n```\nAprès") == ["p:Avant x", "code(ts):let a = 1", "p:Après"])
        #expect(describe("~~~~ python extra\n```\nprint(1)\n~~~~") == ["code(python):```\nprint(1)"])
        #expect(describe("```\n```") == ["code():"])
        #expect(describe("```\n\n  a\n```") == ["code():\n  a"])
    }

    @Test func anOpenFenceHoldsTheCodeSoFar() {
        #expect(describe("Voici\n```sh\nmake") == ["p:Voici", "code(sh):make"])
        #expect(describe("```swift\nlet a\n", isComplete: false) == ["code(swift):let a"])
        #expect(describe("```swift\nlet a\n``", isComplete: false) == ["code(swift):let a"])
        #expect(describe("```", isComplete: false) == ["code():"])
        #expect(describe("```pyt", isComplete: false) == ["code():"])
        #expect(describe("```python\n", isComplete: false) == ["code(python):"])
    }
}

@Suite struct StreamingMarkdownTests {
    @Test func aFirstLineOfCellsIsATableAlready() {
        #expect(describe("| Fichier | Rô", isComplete: false) == ["table(ll):Fichier|Rô"])
        #expect(describe("| Fichier | Rôle |\n", isComplete: false) == ["table(ll):Fichier|Rôle"])
        #expect(describe("| Fichier | Rôle |\n|:--|-", isComplete: false) == ["table(ll):Fichier|Rôle"])
        #expect(describe("| Fichier | Rôle |\n|:-:|--:", isComplete: false) == ["table(cr):Fichier|Rôle"])
        #expect(describe("| a | b |\n|---|---|\n| `x` | **gr", isComplete: false) == ["table(ll):a|b/x|gr"])
    }

    @Test func aGuessedTableThatGetsNoDelimiterFallsBackToAParagraph() {
        #expect(describe("| a | b |\nsuite", isComplete: false) == ["p:| a | b |\nsuite"])
        #expect(describe("| a | b |", isComplete: true) == ["p:| a | b |"])
    }

    @Test func theMarksBeingWrittenAreClosed() {
        #expect(describe("Un **gra", isComplete: false) == ["p:Un gra"])
        #expect(describe("Un **gras*", isComplete: false) == ["p:Un gras"])
        #expect(describe("Un `co", isComplete: false) == ["p:Un co"])
        #expect(describe("Un *it **gr", isComplete: false) == ["p:Un it gr"])
        #expect(describe("Voir [la doc](https://exa", isComplete: false) == ["p:Voir la doc"])
        #expect(describe("Un **", isComplete: false) == ["p:Un "])
        #expect(describe("`", isComplete: false).isEmpty)
        #expect(describe("Un **gra", isComplete: true) == ["p:Un **gra"])
    }

    @Test func anOpenEmphasisRendersAsItWillEnd() {
        let blocks = RenderedMarkdown.render("Un **gra", isComplete: false).blocks
        guard case .paragraph(let text) = blocks.first else {
            Issue.record("no paragraph")
            return
        }
        #expect(text.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
    }

    @Test func aLoneMarkerIsAnItemAlready() {
        #expect(describe("Liste :\n-", isComplete: false) == ["p:Liste :", "ul[]"])
        #expect(describe("- [", isComplete: false) == ["ul[]"])
        #expect(describe("- [x", isComplete: false) == ["ul[]"])
        #expect(describe("- [x]", isComplete: false) == ["ul[[x] ]"])
        #expect(describe("- [lien", isComplete: false) == ["ul[p:[lien]"])
        #expect(describe("Liste :\n-", isComplete: true) == ["p:Liste :\n-"])
    }

    @Test func blocksKeepTheirKindAndPlaceTokenByToken() {
        let document = """
            ## Résumé
            Le middleware `requireAuth` protège **toutes** les routes, voir [la PR](https://github.com/a/b/pull/1).

            | Fichier | Rôle | Lignes |
            |:--------|:----:|-------:|
            | `auth.ts` | **middleware** | 42 |
            | `users.ts` | routes | 128 |

            1. Extraire la vérification
               - lire l'en-tête
               - [x] refuser un token expiré
            2. Brancher le middleware

            > Les routes publiques restent listées.

            ```swift
            /* Five tries
               a minute. */
            let limiter = RateLimit(max: 5)
            ```

            ---

            Fin, *vraiment*.
            """
        let final = RenderedMarkdown.render(document).blocks
        var prefix = ""
        var seen: [String] = []
        for token in tokens(document) {
            prefix += token
            let shapes = RenderedMarkdown.render(prefix, isComplete: false).blocks.map(shape)
            #expect(shapes.count >= seen.count, "a block vanished after \(prefix.debugDescription)")
            for (index, shape) in shapes.enumerated() where index < seen.count {
                // A block keeps its kind; only what it holds grows.
                #expect(
                    shape.prefix(while: { $0 != "(" }) == seen[index].prefix(while: { $0 != "(" }),
                    "\(prefix.debugDescription)")
            }
            seen = shapes
        }
        #expect(final.map(shape) == seen)
        #expect(RenderedMarkdown.render(document, isComplete: false).blocks.map(describe) == final.map(describe))
    }

    @Test func theMemoColorsOnlyTheLastLineOfGrowingCode() {
        var memo = MarkdownMemo()
        let start = "```swift\nlet a = 1\nlet b"
        _ = RenderedMarkdown.render(start, isComplete: false, memo: &memo)
        let grown = RenderedMarkdown.render(start + " = \"b\"", isComplete: false, memo: &memo)
        let fresh = RenderedMarkdown.render(start + " = \"b\"", isComplete: false)
        #expect(grown == fresh)
        guard case .code(let snippet) = grown.blocks.first else {
            Issue.record("no code")
            return
        }
        #expect(snippet.spans.map(\.kind) == [.keyword, .number, .keyword, .string])
    }
}

@Suite struct IncrementalHighlightTests {
    @Test func extendingASnippetColorsLikeColoringItWhole() {
        let code =
            "/* a\nb */ let x = \"y\"\nfunc f() {}\nlet s = \"\"\"\nmulti é 🚀\n\"\"\"\n// déjà\nlet n = 2\n\nreturn 1"
        var previous: CodeSnippet?
        var end = code.startIndex
        while end < code.endIndex {
            end = code.index(after: end)
            let snippet = CodeSnippet(String(code[..<end]), language: "swift", extending: previous)
            #expect(snippet == CodeSnippet(String(code[..<end]), language: "swift"), "\(code[..<end].debugDescription)")
            previous = snippet
        }
    }

    @Test func colorsTheCommonLanguages() {
        func kinds(_ code: String, _ language: String) -> [SyntaxKind] {
            SyntaxHighlighter.spans(in: code, language: language).map(\.kind)
        }
        #expect(kinds("{\"key\": true, \"n\": 1}", "json") == [.property, .keyword, .property, .number])
        #expect(kinds("name: hubloo # comment\n- item: 'x'", "yaml") == [.property, .comment, .property, .string])
        #expect(kinds("SELECT count(*) FROM users", "sql") == [.keyword, .function, .keyword])
        #expect(kinds("@@ -1 +1 @@\n-a\n+b\n c", "diff") == [.meta, .deleted, .inserted])
        #expect(kinds("# Titre\n- `code`", "md") == [.meta, .keyword, .string])
        #expect(
            kinds("def run(x):\n    return \"\"\"a\nb\"\"\"", "py") == [
                .keyword, .function, .keyword, .string, .string,
            ])
        #expect(kinds("const s = `a\nb`", "ts") == [.keyword, .string, .string])
        #expect(kinds("echo $HOME", "bash") == [.keyword])
        #expect(kinds("func main() {}", "go") == [.keyword, .function])
        #expect(kinds("plain 42 \"text\"", "text").isEmpty)
    }
}
