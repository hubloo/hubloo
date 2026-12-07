import AppKit
import Testing

@testable import DesignSystem

/// The body of the timeline card: a dot per event on one rail, the times in a column, and the long
/// gaps said on the rail.
@Suite struct CardTimelineTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let start = Date(timeIntervalSince1970: 1_796_300_000)

    /// A dot a layout draws: a filled circle.
    private struct Dot {
        let frame: CGRect
        let color: NativeColor
    }

    private func dots(_ layout: RowLayout) -> [Dot] {
        layout.items.compactMap { item in
            if case .fill(let frame, let radius, let color) = item, frame.width == frame.height,
                radius == frame.width / 2
            {
                Dot(frame: frame, color: color)
            } else {
                nil
            }
        }
    }

    private func text(_ string: String, in layout: RowLayout) throws -> (block: TextBlock, origin: CGPoint) {
        try #require(layout.texts.first { $0.block.text.string == string })
    }

    /// An event minutes after the start, at 14:02, its time written as the chat writes it.
    private func event(
        _ minutes: Int, _ title: String, detail: String? = nil, status: TimelineTone = .neutral,
        links: [TimelineCardContent.Link] = []
    ) -> TimelineCardContent.Event {
        let clock = (14 * 60 + 2 + minutes) % (24 * 60)
        return TimelineCardContent.Event(
            time: String(format: "%02d:%02d", clock / 60, clock % 60),
            date: start.addingTimeInterval(TimeInterval(minutes * 60)), title: title, detail: detail,
            status: status, links: links)
    }

    @Test func aTimelineDrawsOneDotPerEvent() throws {
        let content = TimelineCardContent(events: [
            event(0, "v1.8.2 deployed", detail: "To every region at once."),
            event(3, "Errors rise to 6 %", status: .attention),
            event(9, "Back to v1.8.1", status: .failure),
            event(18, "Cause found", status: .success),
        ])

        let layout = ConversationLayouts.timelineBody(content, width: width, locale: english)

        let marks = dots(layout)
        #expect(marks.map(\.color) == [.textSecondary, .attention, .danger, .success], "neutral is grey")
        #expect(Set(marks.map(\.frame.midX)).count == 1, "the dots stand on one rail")
        #expect(marks.allSatisfy { $0.frame.width == Size.dot })
        for (dot, title) in zip(marks, content.events.map(\.title)) {
            let text = try text(title, in: layout)
            #expect(text.origin.x > dot.frame.maxX, "the title is on the right of its dot")
            #expect(dot.frame.midY > text.origin.y && dot.frame.midY < text.origin.y + text.block.firstBaseline)
        }
        // The times end in one column on the left of the rail, on the baseline of their title.
        let titles = try ["v1.8.2 deployed", "Back to v1.8.1"].map { try text($0, in: layout) }
        let clocks = try ["14:02", "14:11"].map { try text($0, in: layout) }
        #expect(Set(clocks.map { $0.origin.x + $0.block.size.width }).count == 1)
        #expect(clocks.allSatisfy { $0.origin.x + $0.block.size.width < marks[0].frame.minX })
        for (clock, title) in zip(clocks, titles) {
            let baseline = title.origin.y + title.block.firstBaseline
            #expect(abs(clock.origin.y + clock.block.firstBaseline - baseline) < 0.5)
        }
        let font = try #require(clocks[0].block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(font.isFixedPitch, "the times are monospaced")
        // The detail stands in grey under its title.
        let detail = try text("To every region at once.", in: layout)
        #expect(detail.origin.x == titles[0].origin.x)
        #expect(detail.origin.y >= titles[0].origin.y + titles[0].block.size.height)
        let grey = detail.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(grey == NativeColor.textSecondary.nsColor)
        #expect(layout.height >= (layout.texts.map { $0.origin.y + $0.block.size.height }.max() ?? 0))
        #expect(layout.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width }, "within its width")

        let single = ConversationLayouts.timelineBody(
            TimelineCardContent(events: [event(0, "Only one")]), width: width, locale: english)
        #expect(dots(single).count == 1)
        #expect(single.items.count == 3, "a time, a dot and a title: no rail for one event")
    }

    @Test func aLongGapIsSaid() throws {
        let url = try #require(URL(string: "https://example.com/pull/412"))
        let link = TimelineCardContent.Link(label: "PR #412", url: url)
        let content = TimelineCardContent(events: [
            event(0, "Deploy started"),
            event(90, "Deploy done", status: .success),
            event(90 + 220, "Alert fired", status: .attention, links: [link]),
            event(90 + 220 + 60 * 24 * 3, "Fixed in v1.9", status: .success),
        ])

        let layout = ConversationLayouts.timelineBody(content, width: width, locale: english)

        // An hour and a half says nothing; three hours forty are about four hours; three days are days.
        let lines = layout.texts.map(\.block.text.string).filter { $0.hasSuffix("later") }
        #expect(lines == ["4 h later", "3 days later"])
        let later = try text("4 h later", in: layout)
        let done = try text("Deploy done", in: layout)
        let alert = try text("Alert fired", in: layout)
        #expect(later.origin.y > done.origin.y && later.origin.y < alert.origin.y, "between the two events")
        #expect(later.origin.x == done.origin.x)
        let grey = later.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(grey == NativeColor.textSecondary.nsColor)
        // The rail is dashed beside the line, solid between close events.
        let dashed = layout.items.filter { item in
            if case .stroke(_, _, _, let dash) = item { !dash.isEmpty } else { false }
        }
        #expect(dashed.count == 2)
        #expect(dashed.contains { $0.frame.minY < later.origin.y && $0.frame.maxY > later.origin.y })
        // A link is written as the links of a message, and opens its address.
        let linked = try text("PR #412", in: layout)
        #expect(linked.block.text.attribute(.link, at: 0, effectiveRange: nil) as? URL == link.url)
        let color = linked.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(color == NativeColor.accentText.nsColor)

        // Without the instants, nothing is said: the gaps are not known.
        let unknown = TimelineCardContent(
            events: content.events.map {
                var event = $0
                event.date = nil
                return event
            })
        let quiet = ConversationLayouts.timelineBody(unknown, width: width, locale: english)
        #expect(!quiet.texts.contains { $0.block.text.string.hasSuffix("later") })
        #expect(quiet.height < layout.height)

        let french = ConversationLayouts.timelineBody(content, width: width, locale: Locale(identifier: "fr"))
        let translated = french.texts.map(\.block.text.string).filter { $0.hasSuffix("tard") }
        #expect(translated == ["4 h plus tard", "3 jours plus tard"])
    }

    @Test func aCardOpensOnlyTheLinksAMessageWouldOpen() throws {
        let addresses = ["https://example.com/pull/412", "javascript:alert(1)", "file:///etc/passwd"]
        let links = try addresses.enumerated().map { index, address in
            TimelineCardContent.Link(label: "Link \(index)", url: try #require(URL(string: address)))
        }
        let content = TimelineCardContent(events: [event(0, "Cause found", links: links)])

        let layout = ConversationLayouts.timelineBody(content, width: width, locale: english)

        let line = try #require(layout.texts.first { $0.block.text.string.hasPrefix("Link 0") })
        let text = line.block.text
        var drawn: [String: URL?] = [:]
        for index in addresses.indices {
            let range = (text.string as NSString).range(of: "Link \(index)")
            drawn["Link \(index)"] = text.attribute(.link, at: range.location, effectiveRange: nil) as? URL
            let color = text.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor
            let expected: NativeColor = index == 0 ? .accentText : .textPrimary
            #expect(color == expected.nsColor, "\(addresses[index])")
        }
        #expect(drawn == ["Link 0": links[0].url, "Link 1": nil, "Link 2": nil])

        // Every card draws its links through one piece, which keeps the rule of the messages.
        let rules = [("https://example.com", true), ("javascript:alert(1)", false), ("file:///tmp/x", false)]
        for (address, opens) in rules {
            let url = try #require(URL(string: address))
            let drawn = CardBody.link("Open", url: url, style: .text)
            #expect((drawn.attribute(.link, at: 0, effectiveRange: nil) != nil) == opens, "\(address)")
        }
    }
}
