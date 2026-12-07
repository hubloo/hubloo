#if os(macOS)
    import SwiftUI

    /// GalleryCardDeck is the deck card of the gallery, which `present` shows: its fallback until
    /// the element draws its body.
    struct GalleryCardDeck: View {
        var body: some View {
            GalleryCardEntry("DeckCard (present)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .card, title: "What changed this week"),
                text: "6 slides: the cards, the idle compaction, the remote machines, what comes next.",
                width: width)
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
#endif
