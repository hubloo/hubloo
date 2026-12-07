#if os(macOS)
    import SwiftUI

    /// GalleryCardTimeline is the timeline card of the gallery, which `show_timeline` shows: an
    /// incident, from the deploy that caused it to its fix, a long gap among its events.
    struct GalleryCardTimeline: View {
        var body: some View {
            GalleryCardEntry("TimelineCard (show_timeline)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(symbol: .clock, title: "Incident of December 3"), state: .shown, isOpen: false,
                footer: nil, width: width, locale: .current
            ) { ConversationLayouts.timelineBody(content, width: $0, locale: .current) }
        }

        /// The events of the incident, minutes after its start.
        static var content: TimelineCardContent {
            let start = Date(timeIntervalSinceReferenceDate: 818_000_000)
            func event(
                _ minutes: Int, _ time: String, _ title: String, detail: String? = nil, status: TimelineTone = .neutral,
                links: [TimelineCardContent.Link] = []
            ) -> TimelineCardContent.Event {
                TimelineCardContent.Event(
                    time: time, date: start.addingTimeInterval(TimeInterval(minutes * 60)), title: title,
                    detail: detail, status: status, links: links)
            }
            let links =
                URL(string: "https://github.com/hubloo/hubloo/pull/412").map {
                    [TimelineCardContent.Link(label: "PR #412", url: $0)]
                } ?? []
            return TimelineCardContent(events: [
                event(0, "14:02", "v1.8.2 deployed", detail: "Rolled out to every region at once."),
                event(
                    3, "14:05", "Errors rise to 6 %", detail: "Checkout fails for one request in twenty.",
                    status: .attention),
                event(9, "14:11", "Back to v1.8.1", status: .success),
                event(18, "14:20", "Cause found", detail: "A migration dropped an index under load.", links: links),
                event(260, "18:22", "Fix merged", status: .success),
                event(275, "18:37", "v1.8.3 deployed", status: .success),
            ])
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
