#if os(macOS)
    import SwiftUI

    /// GalleryCardView is the view card of the gallery, which `show_view` shows: its fallback until
    /// the element draws its body.
    struct GalleryCardView: View {
        var body: some View {
            GalleryCardEntry("ViewCard (show_view)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .card, title: "Deploy status"),
                text: "Production runs v1.8.2, deployed 12 minutes ago. Staging runs v1.9.0-rc.1.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardView.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardView.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
