#if os(macOS)
    import SwiftUI

    /// GalleryCardDiff is the diff card of the gallery, which `show_diff` shows: the two places of a
    /// change of fourteen files worth reading, a gap in the first, a new file in the second.
    struct GalleryCardDiff: View {
        var body: some View {
            GalleryCardEntry("DiffCard (show_diff)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(
                    symbol: .diff, title: "The 2 changes to review",
                    tag: ConversationLayouts.diffTag(content, locale: .current)),
                state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width,
                locale: .current
            ) { ConversationLayouts.diffBody(content, width: $0, locale: .current) }
        }

        /// The excerpts of the change.
        static var content: DiffCardContent {
            typealias Line = DiffCardContent.Line
            let idle = DiffCardContent.Excerpt(
                path: "internal/executor/idle.go", added: 9, removed: 3,
                lines: [
                    Line(kind: .context, text: "func (w *watcher) arm(s Session) {", oldNumber: 40, newNumber: 40),
                    Line(kind: .removal, text: "\tdeadline := s.CreatedAt.Add(cacheTTL)", oldNumber: 41),
                    Line(
                        kind: .addition, text: "\tdeadline := s.LastTurnEndedAt.Add(cacheTTL - margin)", newNumber: 41),
                    Line(kind: .addition, text: "\tif !s.Compactable {", newNumber: 42),
                    Line(kind: .addition, text: "\t\treturn", newNumber: 43),
                    Line(kind: .addition, text: "\t}", newNumber: 44),
                    Line(
                        kind: .context, text: "\tw.timers[s.ID] = time.AfterFunc(time.Until(deadline), w.fire)",
                        oldNumber: 42, newNumber: 45),
                    .gap,
                    Line(kind: .context, text: "\tfor id, t := range w.timers {", oldNumber: 90, newNumber: 93),
                    Line(kind: .removal, text: "\t\tt.Stop()", oldNumber: 91),
                    Line(kind: .addition, text: "\t\tt.Stop() // a stopped timer finds no session", newNumber: 94),
                ],
                note:
                    "The deadline now starts at the end of the last turn, not at the creation of the session, with a "
                    + "margin to compact before the cache expires. Check that 30 s of margin suit you.")
            let compact = DiffCardContent.Excerpt(
                path: "apps/runner/src/compact.ts", status: .added, added: 4, removed: 0,
                lines: [
                    Line(
                        kind: .addition, text: "const compactable = !this.pendingTool && this.queue.length === 0;",
                        newNumber: 1),
                    Line(kind: .addition, text: "this.send({ kind: \"idle\", compactable });", newNumber: 2),
                ],
                note: "The runner refuses to be compacted while a tool runs or a message waits.")
            return DiffCardContent(excerpts: [idle, compact], changedFiles: 14, added: 186, removed: 41)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardDiff.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardDiff.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
