#if os(macOS)
    import SwiftUI

    /// GalleryCardForm is the form card of the gallery, which `ask_form` shows: its fallback until
    /// the element draws its body.
    struct GalleryCardForm: View {
        var body: some View {
            GalleryCardEntry("FormCard (ask_form)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .card, title: "Settings of the new connector"),
                text: "Its name, how often it polls, in minutes, and whether a failure notifies you.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardForm.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardForm.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
