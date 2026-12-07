#if os(macOS)
    import SwiftUI

    /// GalleryCardAnnotation is the annotation card of the gallery, which `annotate_image` shows:
    /// its fallback until the element draws its body.
    struct GalleryCardAnnotation: View {
        var body: some View {
            GalleryCardEntry("AnnotationCard (annotate_image)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .edit, title: "Point at what looks wrong"),
                text: "A screenshot of the new session window, for your marks and notes.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardAnnotation.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardAnnotation.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
