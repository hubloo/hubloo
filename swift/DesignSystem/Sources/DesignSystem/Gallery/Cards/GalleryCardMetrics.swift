#if os(macOS)
    import SwiftUI

    /// GalleryCardMetrics is the metrics card of the gallery, which `show_metrics` shows: a benchmark
    /// of the conversation against main, a figure gone the worse way among those gone the better one.
    struct GalleryCardMetrics: View {
        var body: some View {
            GalleryCardEntry("MetricsCard (show_metrics)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(
                    symbol: .metrics, title: "Benchmark of the conversation",
                    tag: ConversationLayouts.metricsTag(content, locale: .current)),
                state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width,
                locale: .current
            ) { ConversationLayouts.metricsBody(content, width: $0, locale: .current) }
        }

        /// The figures of the benchmark.
        static var content: MetricsCardContent {
            MetricsCardContent(
                tiles: [
                    .init(
                        label: "Scroll p95", value: 6.1, unit: "ms", decimals: 1, delta: -2.3, better: .lower,
                        history: [8.6, 8.4, 8.5, 7.9, 6.1]),
                    .init(
                        label: "Memory", value: 182, unit: "MB", delta: 4, better: .lower,
                        history: [176, 177, 178, 178, 182]),
                    .init(
                        label: "Launch", value: 410, unit: "ms", delta: -35, better: .lower,
                        history: [452, 448, 445, 445, 410]),
                    .init(label: "Frames dropped", value: 0, delta: 0, better: .lower, history: [2, 1, 0, 0, 0]),
                ], baseline: "main")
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
