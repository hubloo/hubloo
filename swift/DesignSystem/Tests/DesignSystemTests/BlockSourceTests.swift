import Foundation
import Testing

@testable import DesignSystem

@Suite struct BlockSourceTests {
    private func sources(_ markdown: String, isComplete: Bool = true) -> [String] {
        RenderedMarkdown.render(markdown, isComplete: isComplete).sources.map { source in
            source.map { ($0.isOpen ? "open:" : "") + $0.text } ?? "none"
        }
    }

    @Test func eachBlockKeepsTheTextItWasParsedFrom() {
        #expect(
            sources("# Titre\n\nUn *mot*\nsuite\n\n- a\n- b\n\n---") == [
                "# Titre", "Un *mot*\nsuite", "- a\n- b", "---",
            ])
        #expect(sources("```\nx\n\ny\n```\nfin") == ["```\nx\n\ny\n```", "fin"])
    }

    @Test func theBlockReachingTheLineBeingWrittenIsOpen() {
        #expect(sources("Fait.\n\n**gr", isComplete: false) == ["Fait.", "open:**gr"])
        #expect(sources("Fait.\n\n**gr") == ["Fait.", "**gr"])
    }

    @Test func blocksGivenWholeHaveNoSource() {
        let joined = RenderedMarkdown(joining: [RenderedMarkdown(blocks: [.rule]), RenderedMarkdown.render("a")])
        #expect(joined.blocks.count == 2)
        #expect(joined.sources.map { $0?.text } == [nil, "a"])
    }

    /// The views compare blocks by their sources: two blocks of the same source, in any render of
    /// a document being written, must be the same.
    @Test func blocksOfTheSameSourceAreTheSameTokenByToken() {
        let document = """
            ## Résumé
            Le middleware `requireAuth` protège **toutes** les routes.

            | Fichier | Rôle |
            |:--------|-----:|
            | `auth.ts` | 42 |

            1. Extraire
               - [x] refuser un token expiré
            2. Brancher

            > Les routes publiques.

            ```swift
            let limiter = RateLimit(max: 5)
            ```

            Titre
            ===

            Fin, *vraiment*.
            """
        var seen: [BlockSource: MarkdownBlock] = [:]
        var prefix = ""
        for token in tokens(document) {
            prefix += token
            for isComplete in [false, true] {
                let rendered = RenderedMarkdown.render(prefix, isComplete: isComplete)
                for (block, source) in zip(rendered.blocks, rendered.sources) {
                    guard let source else { continue }
                    if let known = seen[source] {
                        #expect(known == block, "\(source.text.debugDescription)")
                    }
                    seen[source] = block
                }
            }
        }
    }

    @Test func drawnBlocksCompareBySourceAndOtherwiseByValue() {
        let first = DrawnBlock.blocks(of: .render("a\n\nb"))
        #expect(first == DrawnBlock.blocks(of: .render("a\n\nb")))
        #expect(first != DrawnBlock.blocks(of: .render("a\n\nb", isComplete: false)))
        #expect(DrawnBlock.blocks([.rule]) == DrawnBlock.blocks([.rule]))
        #expect(DrawnBlock.blocks([.rule]) != DrawnBlock.blocks([.paragraph("a")]))
    }
}
