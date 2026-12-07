#if os(macOS)
    import SwiftUI

    /// GalleryCardFilePreview is the file preview card of the gallery, which `preview_file` shows:
    /// its fallback until the element draws its body.
    struct GalleryCardFilePreview: View {
        var body: some View {
            GalleryCardEntry("FilePreviewCard (preview_file)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .document, title: "invoice-2026-11.pdf"),
                text: "A PDF of 2 pages: the invoice of November, 1,240 euros.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardFilePreview.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardFilePreview.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
