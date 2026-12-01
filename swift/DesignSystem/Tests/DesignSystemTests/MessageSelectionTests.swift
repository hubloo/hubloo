#if os(macOS)
    import AppKit
    import SwiftUI
    import Testing

    @testable import DesignSystem

    /// The texts of messages drawn for real, in a window off every screen, never shown: each joins
    /// the selection group at its place, so a selection copies the conversation as it reads.
    @MainActor @Suite struct MessageSelectionTests {
        private let answer = """
            ## Résumé
            Les routes sont **protégées** par `requireAuth`.
            - les tests passent
            - la PR est ouverte

            | Fichier | Lignes |
            |:---|---:|
            | auth.ts | 42 |

            ```ts
            let a = 1
            let b = 2
            ```
            """

        private func draw(_ group: TextSelectionGroup) -> NSWindow {
            let root = VStack(alignment: .leading) {
                UserBubble("Où en est l'auth ?").selectionIndex(0)
                AgentMessage(.render(answer)).selectionIndex(1)
                UserBubble("Et la doc ?").selectionIndex(2)
            }
            .frame(width: 600)
            .environment(\.textSelectionGroup, group)
            let window = NSWindow(
                contentRect: CGRect(x: -20_000, y: -20_000, width: 600, height: 800), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: root)
            window.contentView?.layoutSubtreeIfNeeded()
            return window
        }

        @Test func aSelectionAcrossMessagesCopiesEveryBlockAsItReads() {
            let group = TextSelectionGroup()
            let window = draw(group)
            defer { window.contentView = nil }
            group.select(
                TextSelection(
                    anchor: SelectionPoint(path: [0], offset: 10), focus: SelectionPoint(path: [2], offset: 7)))
            #expect(
                group.copiedText == """
                    l'auth ?

                    Résumé

                    Les routes sont protégées par requireAuth.

                    les tests passent
                    la PR est ouverte

                    Fichier\tLignes
                    auth.ts\t42

                    let a = 1
                    let b = 2

                    Et la d
                    """)
        }

        @Test func selectingAllOfAMessageCopiesItAlone() {
            let group = TextSelectionGroup()
            let window = draw(group)
            defer { window.contentView = nil }
            group.selectAll(under: [1])
            #expect(group.copiedText.hasPrefix("Résumé\n\nLes routes"))
            #expect(group.copiedText.hasSuffix("let a = 1\nlet b = 2"))
        }

        @Test func aMessageWithoutAConversationSelectsWithinItself() {
            let window = NSWindow(
                contentRect: CGRect(x: -20_000, y: -20_000, width: 600, height: 800), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: AgentMessage(.render(answer)).frame(width: 600))
            window.contentView?.layoutSubtreeIfNeeded()
            defer { window.contentView = nil }
            let texts = Self.texts(in: window.contentView)
            #expect(texts.count == 9)
            texts.first?.selectAll(nil)
            #expect(texts.last?.selectedRange == NSRange(location: 0, length: 19))
        }

        private static func texts(in view: NSView?) -> [SelectableTextView] {
            guard let view else { return [] }
            return ([view as? SelectableTextView].compactMap { $0 }) + view.subviews.flatMap { texts(in: $0) }
        }
    }
#endif
