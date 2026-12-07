#if os(macOS)
    import SwiftUI

    /// GalleryCardTable is the table card of the gallery, which `show_table` shows: the slowest
    /// routes of an API, sorted by their 95th percentile, longer than its fold.
    struct GalleryCardTable: View {
        var body: some View {
            GalleryCardEntry("TableCard (show_table)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(
                    symbol: .table, title: "Slowest routes",
                    trailing: ConversationLayouts.tableHeaderButtons(locale: .current)),
                state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width,
                locale: .current
            ) { ConversationLayouts.tableBody(content, width: $0, locale: .current) }
        }

        /// The routes, their calls, their latencies and their errors over a day.
        static var content: TableCardContent {
            // A route, then its calls, its latencies and its errors, nil for none.
            func route(_ path: String, _ numbers: Double?...) -> [TableCardContent.Cell] {
                [.text(path)] + numbers.map { $0.map { .number($0) } ?? .empty }
            }
            let rows = [
                route("GET /v1/sessions", 18_204, 96, 812, 0.1),
                route("POST /v1/sessions/:id/prompt", 4_381, 210, 640, 2.4),
                route("GET /v1/history", 2_977, 55, 402, nil),
                route("GET /v1/workspaces/:id/diff", 1_520, 71, 388, 0.3),
                route("GET /v1/sessions/:id/items", 9_812, 38, 301, nil),
                route("POST /v1/sessions", 640, 120, 288, 0.8),
                route("GET /v1/machines", 3_110, 22, 140, nil),
                route("PATCH /v1/history/settings", 96, 12, 35, nil),
                route("GET /v1/sessions/:id/assets/:id", 2_204, 18, 96, nil),
                route("DELETE /v1/sessions/:id", 41, 30, 74, nil),
                route("GET /v1/health", 52_011, 1, 3, nil),
            ]
            return TableCardContent(
                columns: [
                    .init(name: "Route", mono: true), .init(name: "Calls", isNumeric: true),
                    .init(name: "p50", isNumeric: true, unit: "ms"), .init(name: "p95", isNumeric: true, unit: "ms"),
                    .init(name: "Errors", isNumeric: true, unit: "%"),
                ],
                rows: rows, sort: .init(column: 3, descending: true))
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
