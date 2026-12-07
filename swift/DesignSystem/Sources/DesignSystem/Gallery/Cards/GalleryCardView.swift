#if os(macOS)
    import SwiftUI

    /// GalleryCardView is the view card of the gallery, which `show_view` shows: a migration the
    /// agent updates as it copies tables, its tables folded past the first ones, and a button that
    /// pauses it.
    struct GalleryCardView: View {
        var body: some View {
            GalleryCardEntry("ViewCard (show_view)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(symbol: .moduleView, title: "PostgreSQL migration"), state: .shown, isOpen: false,
                isSending: false, buttons: [],
                actions: [CardFooterButton(title: "Pause", command: CardCommand.act("pause"), style: .primary)],
                width: width, locale: .current
            ) { ConversationLayouts.viewBody(content, width: $0, locale: .current) }
        }

        /// The migration, a third of its tables copied.
        static var content: ViewCardContent {
            func table(_ name: String, _ status: ActivityStatus, _ value: String? = nil) -> ViewCardContent.Node {
                .row(
                    ViewCardContent.Row(
                        text: name, mono: true, muted: status == .pending, leading: .status(status), value: value))
            }
            let plan = URL(string: "https://wiki.example.com/migrations/postgres").map {
                ViewCardContent.Node.link(ViewCardContent.Link(label: "Migration plan", url: $0))
            }
            let tables: [ViewCardContent.Node] = [
                table("users", .done, "1.2M rows"), table("sessions", .done, "48k rows"),
                table("events", .working, "2.1M of 9.8M"), table("workspaces", .pending), table("projects", .pending),
                table("invoices", .pending), table("audit_log", .pending),
            ]
            return ViewCardContent(
                nodes: [
                    .section(
                        ViewCardContent.Section(
                            title: "Tables", trailing: "34 / 120",
                            children: [
                                .progress(ViewCardContent.Progress(label: "Copied", fraction: 0.28)),
                                .folded(ViewCardContent.FoldedList(visibleCount: 5, children: tables)),
                            ])),
                    .columns(
                        ViewCardContent.Columns(
                            children: [
                                .tile(ViewCardContent.Tile(label: "Rows copied", value: "3.4", unit: "M")),
                                .tile(ViewCardContent.Tile(label: "Rate", value: "41k", unit: "rows/s")),
                                .tile(ViewCardContent.Tile(label: "Time left", value: "6", unit: "min")),
                            ], divided: true)),
                ] + (plan.map { [$0] } ?? []))
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardView.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardView.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
