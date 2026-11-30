import DesignSystem
import Foundation
import Testing

@testable import Chat

/// A message being written renders from where its last chunk starts: it must render as a render
/// of its whole text would.
@Suite struct StreamingRenderTests {
    @MainActor
    @Test func aMessageBeingWrittenRendersAsAWholeRenderOfItsText() {
        let document = """
            Fait, voici le **plan** :

            - lire l'en-tête
            - refuser un token expiré

              avec un message clair

            | Étape | Durée |
            | --- | --- |
            | tests | 2 s |

            ```swift
            let a = 1

            let b = 2
            ```

            Fin.


            """
        let cache = RenderCache()
        var prefix = ""
        var characters = Substring(document)
        while !characters.isEmpty {
            prefix += characters.prefix(3)
            characters = characters.dropFirst(3)
            let written = cache.markdown(prefix, id: "i", isStreaming: true)
            #expect(written == RenderCache().markdown(prefix, id: "i", isStreaming: true), "\(prefix.debugDescription)")
        }
        #expect(cache.markdown(document, id: "i") == RenderCache().markdown(document, id: "i"))
    }

    @MainActor
    @Test func aTextThatNoLongerCarriesOnTheLastOneRendersWhole() {
        let cache = RenderCache()
        _ = cache.markdown("un\n\ndeux", id: "i", isStreaming: true)
        let rewritten = cache.markdown("autre\n\ntrois", id: "i", isStreaming: true)
        #expect(rewritten == RenderCache().markdown("autre\n\ntrois", id: "i", isStreaming: true))
        #expect(rewritten?.blocks.count == 2)
    }
}
