#if os(macOS)
    import SwiftUI

    /// GalleryCardTimeline is the timeline card of the gallery, which `show_timeline` shows: its
    /// fallback until the element draws its body.
    struct GalleryCardTimeline: View {
        var body: some View {
            GalleryCardEntry("TimelineCard (show_timeline)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .clock, title: "Incident of December 3"),
                text: "14:02 v1.8.2 deployed. 14:05 Errors rise to 6 %. 14:11 Back to v1.8.1. 14:20 Cause found.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardTimeline.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardTimeline.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
