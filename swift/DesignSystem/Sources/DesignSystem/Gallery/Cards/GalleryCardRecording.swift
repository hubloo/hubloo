#if os(macOS)
    import SwiftUI

    /// GalleryCardRecording is the recording card of the gallery, which `show_recording` shows: a
    /// screen recording of the conversation, drawn as its first frame, with its chapters; then the
    /// same card while its video comes.
    struct GalleryCardRecording: View {
        var body: some View {
            GalleryCardEntry("RecordingCard (show_recording)", layout: Self.layout)
            GalleryCardEntry("RecordingCard (show_recording), loading", layout: Self.loading)
        }

        /// The first frame of the recording: a timeline card of the conversation, as a screen shows it.
        static let poster: RecordingPoster? = {
            let screen = CGSize(width: 640, height: 400)
            var frame = RowLayout(width: screen.width, height: screen.height)
            let card = GalleryCardTimeline.layout(width: screen.width - Spacing.xl * 2)
            frame.append(card.offset(right: Spacing.xl, down: Spacing.xl))
            frame.height = screen.height
            guard let appearance = NSAppearance(named: .aqua),
                let image = RowSnapshot.image(of: frame, appearance: appearance, scale: 2, background: .surface)
            else { return nil }
            return RecordingPoster(image: RowImage(image), duration: 24)
        }()

        static let chapters = [
            RecordingCardContent.Chapter(start: 0, label: "The answer starts streaming"),
            RecordingCardContent.Chapter(start: 12.4, label: "The conversation jumps up"),
            RecordingCardContent.Chapter(start: 19, label: "Back at the bottom"),
        ]

        /// The card as the conversation draws it, its first frame read.
        static func layout(width: CGFloat) -> RowLayout {
            card(
                RecordingCardContent(
                    entryID: "gallery", video: poster.map { .ready($0) } ?? .missing, chapters: chapters),
                width: width)
        }

        /// The card while its video comes.
        static func loading(width: CGFloat) -> RowLayout {
            card(
                RecordingCardContent(entryID: "gallery", video: .loading(aspect: nil), chapters: chapters), width: width
            )
        }

        private static func card(_ content: RecordingCardContent, width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(
                    symbol: .recording, title: "Reproducing the scroll jump",
                    tag: ConversationLayouts.recordingTag(content, locale: .current)), state: .shown, isOpen: false,
                isSending: false, buttons: [], actions: [], width: width, locale: .current
            ) { ConversationLayouts.recordingBody(content, width: $0, locale: .current) }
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
