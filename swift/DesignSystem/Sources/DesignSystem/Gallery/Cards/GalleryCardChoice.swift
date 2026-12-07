#if os(macOS)
    import SwiftUI

    /// GalleryCardChoice is the choice card of the gallery, which `ask_choice` shows: its fallback
    /// until the element draws its body.
    struct GalleryCardChoice: View {
        var body: some View {
            GalleryCardEntry("ChoiceCard (ask_choice)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .card, title: "Which layout for the settings?"),
                text: "1. A sidebar of sections, recommended. 2. Tabs at the top. 3. One long page.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardChoice.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardChoice.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
