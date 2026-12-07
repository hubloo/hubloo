#if os(macOS)
    import SwiftUI

    /// GalleryCardRecording is the recording card of the gallery, which `show_recording` shows: its
    /// fallback until the element draws its body.
    struct GalleryCardRecording: View {
        var body: some View {
            GalleryCardEntry("RecordingCard (show_recording)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .card, title: "Reproducing the scroll jump"),
                text: "A screen recording of 24 seconds: the conversation jumps up as the answer streams in, at 0:12.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardRecording.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardRecording.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
