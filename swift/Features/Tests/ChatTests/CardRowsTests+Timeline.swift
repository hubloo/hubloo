import DesignSystem
import Foundation
import SwiftProtobuf
import Testing

@testable import Chat
@testable import Kit

/// The timeline card, a reference element: its events mapped onto the timeline of the design
/// system.
extension CardRowsTests {
    /// December 3 at 14:02, in the time zone of the Mac running the tests.
    static let incident =
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 14, minute: 2)) ?? .now

    /// An event of a timeline minutes after the incident, nil minutes for one that says no time.
    static func event(
        _ minutes: Int?, _ title: String, detail: String = "", status: Hubloo_V1_TimelineStatus = .neutral,
        links: [(String, String)] = []
    ) -> Hubloo_V1_TimelineEvent {
        .with { event in
            if let minutes {
                event.time = Google_Protobuf_Timestamp(date: incident.addingTimeInterval(Double(minutes) * 60))
            }
            event.title = title
            event.detail = detail
            event.status = status
            event.links = links.map { link in
                .with {
                    $0.label = link.0
                    $0.url = link.1
                }
            }
        }
    }

    /// A card of `show_timeline` showing events.
    static func timeline(_ events: [Hubloo_V1_TimelineEvent]) -> Hubloo_V1_Card {
        .with {
            $0.cardID = "crd_3"
            $0.toolName = "show_timeline"
            $0.title = "Incident of December 3"
            $0.fallbackText = "14:02 Deployment of v1.8.2."
            $0.symbol = "clock"
            $0.state = .shown
            $0.timeline = .with { $0.events = events }
        }
    }

    @Test func aTimelineMapsItsEventsOntoTheDesignSystem() throws {
        let timeline = Self.timeline([
            Self.event(0, "Deployment of v1.8.2", links: [("PR #412", "https://example.com/pull/412"), ("None", "")]),
            Self.event(3, "Errors rise", detail: "On POST /prompt", status: .attention),
            Self.event(nil, "Rollback", status: .failure),
            Self.event(18, "Cause found", status: .success),
            Self.event(20, "Noted", status: .unspecified),
        ]).timeline

        let content = try #require(CardRows.timelineContent(timeline))

        let minute: TimeInterval = 60
        #expect(
            content.events.map(\.title) == ["Deployment of v1.8.2", "Errors rise", "Rollback", "Cause found", "Noted"])
        #expect(
            content.events.map { $0.date.timeIntervalSince(Self.incident) / minute } == [0, 3, 3, 18, 20],
            "an event without a time takes the time of the one before")
        #expect(content.events.map(\.status) == [.neutral, .attention, .failure, .success, .neutral])
        #expect(content.events.map(\.detail) == [nil, "On POST /prompt", nil, nil, nil], "an empty detail is none")
        let links = content.events[0].links
        #expect(links.map(\.label) == ["PR #412"], "a link without an address is dropped")
        #expect(links.first?.url == URL(string: "https://example.com/pull/412"))
        #expect(CardRows.timelineTone(.UNRECOGNIZED(9)) == .neutral, "a status of a newer service")

        let undated = Self.timeline([Self.event(nil, "Somewhen")]).timeline
        #expect(CardRows.timelineContent(undated) == nil, "nothing tells when it happened")
        let first = try #require(
            CardRows.timelineContent(Self.timeline([Self.event(nil, "A"), Self.event(5, "B")]).timeline))
        #expect(
            first.events.map(\.date) == [
                Self.incident.addingTimeInterval(5 * minute), Self.incident.addingTimeInterval(5 * minute),
            ])
    }

    @Test func aTimelineCardDrawsItsEventsAndSaysTheirTones() {
        let card = Self.timeline([
            Self.event(0, "Deployment of v1.8.2"), Self.event(9, "Rollback", status: .failure),
        ])

        let laid = cardLayout(card)

        #expect(texts(laid).contains("Incident of December 3") && texts(laid).contains("Rollback"))
        #expect(!texts(laid).contains("14:02 Deployment of v1.8.2."), "the events, not the fallback")
        #expect(laid.spokenText.contains("Rollback, failure"), "VoiceOver says the tone its dot tells")
        #expect(laid.hits.isEmpty, "a timeline asks nothing")

        let undated = cardLayout(Self.timeline([Self.event(nil, "Somewhen")]))
        #expect(texts(undated).contains("14:02 Deployment of v1.8.2."), "an undated timeline draws its fallback")
    }
}
