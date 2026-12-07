#if os(macOS)
    import SwiftUI

    /// GalleryCardSummary is the summary card of the gallery, which `complete_session` shows: its
    /// fallback until the element draws its body.
    struct GalleryCardSummary: View {
        var body: some View {
            GalleryCardEntry("SummaryCard (complete_session)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .done, title: "Cards in the conversation"),
                text: "12 files changed, 840 lines added and 120 removed. The tests pass.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardSummary.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardSummary.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
