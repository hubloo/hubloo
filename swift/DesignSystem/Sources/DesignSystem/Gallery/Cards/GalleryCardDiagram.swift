#if os(macOS)
    import SwiftUI

    /// GalleryCardDiagram is the diagram card of the gallery, which `show_diagram` shows: the path of
    /// a prompt from the app to the agent, from left to right, the runner highlighted.
    struct GalleryCardDiagram: View {
        var body: some View {
            GalleryCardEntry("DiagramCard (show_diagram)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(symbol: .diagram, title: "From a message to the agent"), state: .shown,
                isOpen: false, isSending: false, buttons: [], actions: [], width: width, locale: .current
            ) { ConversationLayouts.diagramBody(content, width: $0, locale: .current) }
        }

        /// The app, the service, its store, the runner and the SDK of the agent.
        static var content: DiagramCardContent {
            .flowchart(
                DiagramCardContent.Flowchart(
                    direction: .leftRight,
                    nodes: [
                        DiagramCardContent.Node("Mac app", shape: .rounded),
                        DiagramCardContent.Node("Service"),
                        DiagramCardContent.Node("Runner", isHighlighted: true),
                        DiagramCardContent.Node("Agent SDK", shape: .stadium),
                        DiagramCardContent.Node("SQLite", shape: .cylinder),
                    ],
                    edges: [
                        DiagramCardContent.Edge(from: 0, to: 1, label: "Unix socket"),
                        DiagramCardContent.Edge(from: 1, to: 2, label: "frames"),
                        DiagramCardContent.Edge(from: 2, to: 3),
                        DiagramCardContent.Edge(from: 1, to: 4, line: .dotted),
                    ]))
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardDiagram.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardDiagram.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
