#if os(macOS)
    import SwiftUI

    /// GalleryCardOpen is the open card of the gallery, which `open` shows: what the agent hands the
    /// reader once the widget is built, a file, two folders and the dev server.
    struct GalleryCardOpen: View {
        var body: some View {
            GalleryCardEntry("OpenCard (open)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(symbol: .openApp, title: "The build of the widget"), state: .shown, isOpen: false,
                isSending: false, buttons: [], actions: [], width: width, locale: .current
            ) { ConversationLayouts.openBody(content, width: $0, locale: .current) }
        }

        /// The targets of the card, on this Mac.
        static var content: OpenCardContent {
            OpenCardContent(
                targets: [
                    .init(kind: .file, location: "apps/mac/project.yml", command: "card/target/0"),
                    .init(kind: .finder, location: "out/widget", command: "card/target/1"),
                    .init(kind: .terminal, location: "", command: "card/target/2"),
                    .init(
                        kind: .web, label: "Dev server", location: "http://localhost:5173/", command: "card/target/3"),
                ], folderName: "hubloo")
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardOpen.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardOpen.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
