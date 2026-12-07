import AppKit
import Testing

@testable import DesignSystem

/// The body of the timeline card: a dot per event on one rail, the times in a column, the long
/// gaps said on the rail, and what VoiceOver says of it.
@Suite struct CardTimelineTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")
    /// December 7 at 14:02, in the time zone of the Mac running the tests, which the times follow.
    private let start =
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 14, minute: 2)) ?? .now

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

    /// The times of a layout, from the top: its monospaced texts.
    private func times(_ layout: RowLayout) -> [String] {
        layout.texts.filter { text in
            (text.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.isFixedPitch == true
        }.sorted { $0.origin.y < $1.origin.y }.map(\.block.text.string)
    }

    /// The hour and minute minutes after the start, as the reader of locale writes them.
    private func clock(_ minutes: Int, _ locale: Locale) -> String {
        start.addingTimeInterval(TimeInterval(minutes * 60)).formatted(.dateTime.hour().minute().locale(locale))
    }

    /// An event minutes after the start.
    private func event(
        _ minutes: Int, _ title: String, detail: String? = nil, status: TimelineTone = .neutral,
        links: [TimelineCardContent.Link] = []
    ) -> TimelineCardContent.Event {
        TimelineCardContent.Event(
            date: start.addingTimeInterval(TimeInterval(minutes * 60)), title: title, detail: detail, status: status,
            links: links)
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
        let clocks = try [clock(0, english), clock(9, english)].map { try text($0, in: layout) }
        #expect(Set(clocks.map { $0.origin.x + $0.block.size.width }).count == 1)
        #expect(clocks.allSatisfy { $0.origin.x + $0.block.size.width < marks[0].frame.minX })
        for (clock, title) in zip(clocks, titles) {
            let baseline = title.origin.y + title.block.firstBaseline
            #expect(abs(clock.origin.y + clock.block.firstBaseline - baseline) < 0.5)
        }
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

    @Test func aTimeIsWrittenForTheReaderWithItsDayWhenTheDayChanges() {
        // December 7 at 14:02 and 14:11, then December 8 at 09:15 and 09:40.
        let content = TimelineCardContent(events: [
            event(0, "Deploy started"), event(9, "Deploy done"), event(1153, "Alert fired"), event(1178, "Fixed"),
        ])

        let inFrench = times(ConversationLayouts.timelineBody(content, width: width, locale: french))
        let inEnglish = times(ConversationLayouts.timelineBody(content, width: width, locale: english))

        #expect(inFrench.count == 4 && inEnglish.count == 4)
        #expect(inFrench[0] == "14:02" && inFrench[1] == "14:11" && inFrench[3] == "09:40", "the hour of the reader")
        #expect(inFrench[2].contains("8 déc.") && inFrench[2].contains("09:15"), "the day, which changed")
        #expect(inEnglish[0].contains("2:02") && inEnglish[0].contains("PM"), "the clock of the reader")
        #expect(inEnglish[2].contains("Dec 8") && inEnglish[2].contains("9:15"))
        #expect(!inEnglish[3].contains("Dec"), "the same day as the event before")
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

        // Out of order, nothing is said.
        let reversed = TimelineCardContent(events: content.events.reversed())
        let quiet = ConversationLayouts.timelineBody(reversed, width: width, locale: english)
        #expect(!quiet.texts.contains { $0.block.text.string.hasSuffix("later") })

        let inFrench = ConversationLayouts.timelineBody(content, width: width, locale: french)
        let translated = inFrench.texts.map(\.block.text.string).filter { $0.hasSuffix("tard") }
        #expect(translated == ["4 h plus tard", "3 jours plus tard"])
    }

    @Test func aGapIsSaidPastTwoHoursAndInDaysFromTwoDays() {
        let content = TimelineCardContent(events: [
            event(0, "Started"),
            event(120, "Two hours on"),
            event(120 + 121, "Two hours and a minute on"),
            event(241 + 47 * 60, "Forty-seven hours on"),
            event(241 + 47 * 60 + 48 * 60, "Forty-eight hours on"),
        ])

        let inEnglish = ConversationLayouts.timelineBody(content, width: width, locale: english)
        let inFrench = ConversationLayouts.timelineBody(content, width: width, locale: french)

        let said = inEnglish.texts.map(\.block.text.string).filter { $0.hasSuffix("later") }
        #expect(said == ["2 h later", "47 h later", "2 days later"], "two hours exactly say nothing")
        let translated = inFrench.texts.map(\.block.text.string).filter { $0.hasSuffix("plus tard") }
        #expect(translated == ["2 h plus tard", "47 h plus tard", "2 jours plus tard"])
    }

    @Test func aTimelineSaysTheToneOfEachEvent() throws {
        let url = try #require(URL(string: "https://example.com/pull/412"))
        let content = TimelineCardContent(events: [
            event(0, "Deploy started"),
            event(3, "Errors rise", detail: "One request in twenty.", status: .attention),
            event(9, "Back to v1.8.1", status: .failure),
            event(260, "Fixed", status: .success, links: [TimelineCardContent.Link(label: "PR #412", url: url)]),
        ])

        let inFrench = ConversationLayouts.timelineBody(content, width: width, locale: french).spokenText
        let inEnglish = ConversationLayouts.timelineBody(content, width: width, locale: english).spokenText

        // One sentence per event, its tone said after its title, nothing for a neutral one, and the
        // long gaps between them.
        #expect(
            inFrench.components(separatedBy: "\n") == [
                "14:02, Deploy started",
                "14:05, Errors rise, avertissement, One request in twenty.",
                "14:11, Back to v1.8.1, échec",
                "4 h plus tard",
                "18:22, Fixed, succès, PR #412",
            ])
        #expect(
            inEnglish.components(separatedBy: "\n") == [
                "\(clock(0, english)), Deploy started",
                "\(clock(3, english)), Errors rise, warning, One request in twenty.",
                "\(clock(9, english)), Back to v1.8.1, failure",
                "4 h later",
                "\(clock(260, english)), Fixed, success, PR #412",
            ])
        let tones = TimelineTone.allCases.map { $0.spokenName(locale: english) }
        #expect(tones == [nil, "success", "warning", "failure"], "nothing said of a neutral event")
        // The card reads it after its heading.
        let card = ConversationLayouts.card(
            header: CardHeader(symbol: .clock, title: "Incident"), state: .shown, isOpen: false, isSending: false,
            buttons: [], actions: [], width: width, locale: english
        ) { ConversationLayouts.timelineBody(content, width: $0, locale: english) }
        #expect(card.spokenText.hasPrefix("Incident") && card.spokenText.hasSuffix("\n" + inEnglish))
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

        // Every card draws its links through one piece, which looks like the links of the messages.
        let rules = [
            ("https://example.com", true), ("mailto:team@example.com", true), ("javascript:alert(1)", false),
            ("file:///tmp/x", false), ("https:///etc/passwd", false), ("https:example.com", false),
        ]
        for (address, opens) in rules {
            let url = try #require(URL(string: address))
            let drawn = CardBody.link("Open", url: url, style: .text)
            #expect((drawn.attribute(.link, at: 0, effectiveRange: nil) != nil) == opens, "\(address)")
        }
    }
}
