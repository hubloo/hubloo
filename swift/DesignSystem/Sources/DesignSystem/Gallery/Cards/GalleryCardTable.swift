#if os(macOS)
    import SwiftUI

    /// GalleryCardTable is the table card of the gallery, which `show_table` shows: its fallback
    /// until the element draws its body.
    struct GalleryCardTable: View {
        var body: some View {
            GalleryCardEntry("TableCard (show_table)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .card, title: "The slowest tests"),
                text: "StoreTests.resync 4.2 s, ChatTests.scroll 3.8 s, SidebarTests.search 2.9 s, and 2 more.",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardTable.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardTable.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
