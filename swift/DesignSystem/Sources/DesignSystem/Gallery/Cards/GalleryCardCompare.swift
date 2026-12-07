#if os(macOS)
    import SwiftUI

    /// GalleryCardCompare is the compare card of the gallery, which `compare_images` shows: its
    /// fallback until the element draws its body.
    struct GalleryCardCompare: View {
        var body: some View {
            GalleryCardEntry("CompareCard (compare_images)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .photo, title: "The sidebar before and after"),
                text: "The sidebar before the change and after it, its rows 4 points tighter.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardCompare.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardCompare.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
