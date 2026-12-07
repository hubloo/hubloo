#if os(macOS)
    import SwiftUI

    /// GalleryCardCodeTour is the code tour card of the gallery, which `code_tour` shows: its
    /// fallback until the element draws its body.
    struct GalleryCardCodeTour: View {
        var body: some View {
            GalleryCardEntry("CodeTourCard (code_tour)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .fileText, title: "How a question waits"),
                text: "4 steps: the tool blocks in run.go, stores the card in cards.go, then waits for the answer.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardCodeTour.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardCodeTour.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
