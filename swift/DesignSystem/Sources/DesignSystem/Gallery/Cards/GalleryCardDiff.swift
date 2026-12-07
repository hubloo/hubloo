#if os(macOS)
    import SwiftUI

    /// GalleryCardDiff is the diff card of the gallery, which `show_diff` shows: its fallback until
    /// the element draws its body.
    struct GalleryCardDiff: View {
        var body: some View {
            GalleryCardEntry("DiffCard (show_diff)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .document, title: "The change to the poller"),
                text: "2 files, 18 lines added and 6 removed: the poller waits for the rate limit.",
                width: width)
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
