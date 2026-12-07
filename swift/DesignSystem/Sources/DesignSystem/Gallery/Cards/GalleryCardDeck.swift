#if os(macOS)
    import SwiftUI

    /// GalleryCardDeck is the deck card of the gallery, which `present` shows: a review of the week
    /// in five slides, on its second, which sets its text beside an aside.
    struct GalleryCardDeck: View {
        var body: some View {
            GalleryCardEntry("DeckCard (present)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(
                    symbol: .deck, title: "What changed this week",
                    tag: ConversationLayouts.deckTag(content, locale: .current),
                    trailing: ConversationLayouts.deckButtons(content, locale: .current)),
                state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width,
                locale: .current
            ) { ConversationLayouts.deckBody(content, width: $0, locale: .current) }
        }

        /// The slides of the review, the second shown.
        static var content: DeckCardContent {
            DeckCardContent(
                slides: [
                    DeckCardContent.Slide(
                        layout: .title, markdown: "# What changed this week\nFor the review on Monday"),
                    DeckCardContent.Slide(
                        layout: .twoColumns,
                        markdown:
                            "## An idle session loses its cache\n- The cache of the model expires after 5 min\n"
                            + "- The next message reads the whole context again\n- Slower, and dearer",
                        aside: "**Compact at 4 min 30**, just before it expires.\n\nThe chat marks it in place.",
                        notes: "Measured on 40 sessions of last week."),
                    DeckCardContent.Slide(
                        layout: .figures, markdown: "## The first message after a pause",
                        figures: [
                            DeckCardContent.Figure(value: "−62 %", label: "response time"),
                            DeckCardContent.Figure(value: "−48 %", label: "tokens read again"),
                        ]),
                    DeckCardContent.Slide(
                        layout: .image, markdown: "## The marker in the chat",
                        picture: DeckCardContent.Picture(id: "ast_marker", name: "marker.png", aspect: 2)),
                    DeckCardContent.Slide(markdown: "## Next\n- Measure it in production for a week"),
                ], shown: 1)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardDeck.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardDeck.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Presenter") {
        DeckPresenter(DeckPresentedImages(GalleryCardDeck.content, pixels: 1024) { _, _ in nil }, close: {})
            .frame(width: Size.composer, height: Size.editorHeight)
    }
#endif
