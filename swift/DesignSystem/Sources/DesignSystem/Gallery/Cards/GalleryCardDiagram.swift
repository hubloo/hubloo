#if os(macOS)
    import SwiftUI

    /// GalleryCardDiagram is the diagram card of the gallery, which `show_diagram` shows: its
    /// fallback until the element draws its body.
    struct GalleryCardDiagram: View {
        var body: some View {
            GalleryCardEntry("DiagramCard (show_diagram)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .card, title: "How a card reaches the app"),
                text: "The agent calls the tool, the service stores the card, the stream brings it to the app.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardDiagram.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardDiagram.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
