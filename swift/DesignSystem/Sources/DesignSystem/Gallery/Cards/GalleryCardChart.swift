#if os(macOS)
    import SwiftUI

    /// GalleryCardChart is the chart card of the gallery, which `show_chart` shows: its fallback
    /// until the element draws its body.
    struct GalleryCardChart: View {
        var body: some View {
            GalleryCardEntry("ChartCard (show_chart)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .card, title: "Errors per minute"),
                text: "Under 1 until 14:05, a peak of 62 at 14:08, back under 1 at 14:12.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardChart.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardChart.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
