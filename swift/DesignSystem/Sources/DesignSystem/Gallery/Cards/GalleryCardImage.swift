#if os(macOS)
    import SwiftUI

    /// GalleryCardImage is the image card of the gallery, which `show_image` shows: its fallback
    /// until the element draws its body.
    struct GalleryCardImage: View {
        var body: some View {
            GalleryCardEntry("ImageCard (show_image)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .photo, title: "The settings window after the change"),
                text: "A screenshot of the settings window: the new Compaction toggle is on, under General.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardImage.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardImage.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
