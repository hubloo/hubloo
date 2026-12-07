#if os(macOS)
    import SwiftUI

    /// GalleryCardOpen is the open card of the gallery, which `open` shows: its fallback until the
    /// element draws its body.
    struct GalleryCardOpen: View {
        var body: some View {
            GalleryCardEntry("OpenCard (open)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .externalLink, title: "Open the results"),
                text: "coverage/index.html, the pull request #412, and the folder of the screenshots.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardOpen.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardOpen.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
