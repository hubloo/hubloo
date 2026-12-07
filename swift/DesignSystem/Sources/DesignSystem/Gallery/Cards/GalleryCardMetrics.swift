#if os(macOS)
    import SwiftUI

    /// GalleryCardMetrics is the metrics card of the gallery, which `show_metrics` shows: its
    /// fallback until the element draws its body.
    struct GalleryCardMetrics: View {
        var body: some View {
            GalleryCardEntry("MetricsCard (show_metrics)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .card, title: "Benchmark of the conversation"),
                text: "Scroll p95: 6.1 ms, 2.3 ms less. Memory: 182 MB, 4 MB more. Launch: 410 ms, 35 ms less.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardMetrics.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardMetrics.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
