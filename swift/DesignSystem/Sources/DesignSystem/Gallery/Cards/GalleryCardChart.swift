#if os(macOS)
    import SwiftUI

    /// GalleryCardChart is the chart card of the gallery, which `show_chart` shows: the cold start of
    /// a branch against main, commit by commit, then the size of the bundles before and after it.
    struct GalleryCardChart: View {
        var body: some View {
            GalleryCardEntry("ChartCard (show_chart)", layout: Self.layout)
            GalleryCardEntry("ChartCard (show_chart), bars", layout: Self.bars)
        }

        /// The lines of the cold start, as the conversation draws them.
        static func layout(width: CGFloat) -> RowLayout {
            let content = ChartCardContent(
                kind: .line, labels: ["a41", "a42", "a43", "a44", "a45", "a46", "a47", "a48"],
                series: [
                    .init(name: "main", values: [412, 416, 409, 421, 418, 424, 419, 426]),
                    .init(name: "branch", values: [405, 398, 371, 352, 341, 338, 336, 333]),
                ], unit: "ms")
            return card("Cold start by commit", content: content, width: width)
        }

        /// The bars of the bundles, as the conversation draws them.
        static func bars(width: CGFloat) -> RowLayout {
            let content = ChartCardContent(
                kind: .bar, labels: ["app", "kit", "design-system", "features", "runner"],
                series: [
                    .init(name: "Before", values: [4.2, 1.8, 2.6, 6.1, 3.4]),
                    .init(name: "After", values: [3.1, 1.7, 2.2, 4.4, 3.5]),
                ], unit: "MB")
            return card("Bundle size by package", content: content, width: width)
        }

        private static func card(_ title: String, content: ChartCardContent, width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(symbol: .chart, title: title), state: .shown, isOpen: false, isSending: false,
                buttons: [], actions: [], width: width, locale: .current
            ) { ConversationLayouts.chartBody(content, width: $0, locale: .current) }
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
