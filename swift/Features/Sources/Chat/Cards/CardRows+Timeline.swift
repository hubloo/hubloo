import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_timeline` (`TimelineCard`), mapped onto the design system: its events drawn as
/// a timeline, which writes their times for the reader and says their tones to VoiceOver. It hosts
/// no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The timeline card laid out at width, in the state the reader left it in.
    static func timeline(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard let content = timelineContent(entry.card.timeline) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        return ConversationLayouts.card(
            header: header(entry, default: .clock), state: displayState(entry, locale: locale), isOpen: state.isOpen,
            isSending: state.isSending, buttons: [], actions: actionButtons(entry), width: width, locale: locale
        ) { ConversationLayouts.timelineBody(content, width: $0, locale: locale) }
    }

    /// The events of a timeline as the design system draws them; nil for one without an event that
    /// says when it happened, which draws its fallback. An event without a time, which the service
    /// never sends, takes the time of the event before it, or of the first that has one.
    static func timelineContent(_ timeline: Hubloo_V1_TimelineCard) -> TimelineCardContent? {
        guard var date = timeline.events.first(where: \.hasTime)?.time.date else { return nil }
        let events = timeline.events.map { event in
            if event.hasTime { date = event.time.date }
            return TimelineCardContent.Event(
                date: date, title: event.title, detail: event.detail.isEmpty ? nil : event.detail,
                status: timelineTone(event.status),
                links: event.links.compactMap { link in
                    URL(string: link.url).map { TimelineCardContent.Link(label: link.label, url: $0) }
                })
        }
        return TimelineCardContent(events: events)
    }

    /// The tone of an event as its status says; neutral for none or for a status this app does not
    /// know.
    static func timelineTone(_ status: Hubloo_V1_TimelineStatus) -> TimelineTone {
        switch status {
        case .success: .success
        case .attention: .attention
        case .failure: .failure
        case .neutral, .unspecified, .UNRECOGNIZED: .neutral
        }
    }

    /// The view the timeline card hosts in its slot: none.
    @MainActor
    static func timelineView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the timeline card sends: none.
    static func timelineAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the timeline card: it takes none.
    @MainActor
    static func performTimeline(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        false
    }
}
