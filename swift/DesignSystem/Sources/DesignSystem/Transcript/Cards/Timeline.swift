import Foundation

#if os(macOS)
    import AppKit
#endif

/// TimelineTone is how an event of a timeline went, which the dot of the event tells.
public enum TimelineTone: Sendable, Hashable, CaseIterable {
    /// Neither good nor bad: a quiet grey dot.
    case neutral
    /// It went well.
    case success
    /// It needs the attention of the reader.
    case attention
    /// It failed.
    case failure

    /// What VoiceOver says of an event of the tone, after its title, as its dot tells it by color
    /// alone; nil for a neutral one, which has nothing to say.
    func spokenName(locale: Locale) -> String? {
        let name: LocalizedStringResource? =
            switch self {
            case .neutral: nil
            case .success: LocalizedStringResource("success", table: "CardTimeline", bundle: #bundle)
            case .attention: LocalizedStringResource("warning", table: "CardTimeline", bundle: #bundle)
            case .failure: LocalizedStringResource("failure", table: "CardTimeline", bundle: #bundle)
            }
        return name?.string(in: locale)
    }
}

/// TimelineCardContent is what a timeline card shows: events in the order they happened.
public struct TimelineCardContent: Sendable, Hashable {
    /// Event is one event of a timeline.
    public struct Event: Sendable, Hashable {
        /// The instant it happened: the card writes its time in the clock of the reader, and says
        /// how long passed since the event before.
        public var date: Date
        /// What happened, in a few words.
        public var title: String
        /// More about it, in plain text; nil for nothing.
        public var detail: String?
        /// How it went: the color of its dot, and the word VoiceOver says of it.
        public var status: TimelineTone
        /// The links it shows under its text.
        public var links: [Link]

        public init(
            date: Date, title: String, detail: String? = nil, status: TimelineTone = .neutral, links: [Link] = []
        ) {
            self.date = date
            self.title = title
            self.detail = detail
            self.status = status
            self.links = links
        }
    }

    /// Link is a link an event shows: its text, and the address a click opens.
    public struct Link: Sendable, Hashable {
        /// The text the link shows.
        public var label: String
        /// The address a click opens, when a link of the agent may open it; otherwise the label
        /// shows as plain text.
        public var url: URL

        public init(label: String, url: URL) {
            self.label = label
            self.url = url
        }
    }

    /// The events, oldest first.
    public var events: [Event]

    public init(events: [Event]) {
        self.events = events
    }
}

#if os(macOS)
    extension ConversationLayouts {
        /// The time between two events past which the rail says how long passed.
        static let timelineLongGap: TimeInterval = 2 * 60 * 60

        /// The body of a timeline card: its events one under the other, oldest first. Each is a dot
        /// on one thin rail, in the color of its tone, a neutral one grey; its time stands in a
        /// column on the left of the rail, its day too when it is not the day of the event before,
        /// and its title on the right, its detail in grey and its links under it, written as the
        /// links of a message, but for an address no link of the agent may open, drawn as plain
        /// text. Two events more than two hours apart have a grey line between them saying how long
        /// passed, the rail dashed beside it. VoiceOver reads it as `timelineSpokenText`, which says
        /// the tone each dot tells by color.
        public static func timelineBody(_ content: TimelineCardContent, width: CGFloat, locale: Locale) -> RowLayout {
            var result = TimelineLayout(content, width: width, locale: locale).layout()
            result.accessibilityLabel = timelineSpokenText(content, locale: locale)
            return result
        }

        /// What VoiceOver says of the body of a timeline card, in place of its texts: a sentence per
        /// event, its time, its title, the word of its tone the dot tells by color, its detail and
        /// its links, and the lines saying how long passed between two, one a line.
        private static func timelineSpokenText(_ content: TimelineCardContent, locale: Locale) -> String {
            let words = TimelineWords(content.events, locale: locale)
            var lines: [String] = []
            for (index, event) in content.events.enumerated() {
                if index > 0, let later = words.later(before: index) { lines.append(later) }
                let parts = [
                    words.times[index], event.title, event.status.spokenName(locale: locale), event.trimmedDetail,
                ]
                lines.append(AccessibilityText.sentence(parts + event.links.map { Optional($0.label) }))
            }
            return lines.joined(separator: "\n")
        }
    }

    extension TimelineTone {
        /// The color of the dot of an event of the tone. A neutral dot takes the grey of the icons
        /// of the tools: the grey of the rail would melt into the dark card.
        var dotColor: NativeColor {
            switch self {
            case .neutral: .textSecondary
            case .success: .success
            case .attention: .attention
            case .failure: .danger
            }
        }
    }

    extension TimelineCardContent.Event {
        /// The detail without the blanks around it, nil when nothing is left.
        var trimmedDetail: String? {
            guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else {
                return nil
            }
            return detail
        }
    }

    /// TimelineWords writes what a timeline says in the language of its reader: the time of each
    /// event and how long passed between two. The drawing and VoiceOver read the same words.
    private struct TimelineWords {
        let events: [TimelineCardContent.Event]
        let locale: Locale
        /// The time of each event, in the clock of the reader, with its day when the event before
        /// happened on another day.
        let times: [String]

        init(_ events: [TimelineCardContent.Event], locale: Locale) {
            self.events = events
            self.locale = locale
            let clock = Date.FormatStyle.dateTime.hour().minute().locale(locale)
            let dated = Date.FormatStyle.dateTime.day().month(.abbreviated).hour().minute().locale(locale)
            times = events.indices.map { index in
                let date = events[index].date
                let isSameDay = index == 0 || Calendar.current.isDate(date, inSameDayAs: events[index - 1].date)
                return date.formatted(isSameDay ? clock : dated)
            }
        }

        /// How long passed between the event at index and the one before, nil when they are two
        /// hours apart or less, or out of order. Past two days, hours read worse than days.
        func later(before index: Int) -> String? {
            let interval = events[index].date.timeIntervalSince(events[index - 1].date)
            guard interval.isFinite, interval > ConversationLayouts.timelineLongGap else { return nil }
            let hours = Int((min(interval, Format.longestInterval) / 3600).rounded())
            let days = Int((Double(hours) / 24).rounded())
            let text =
                hours < 48
                ? LocalizedStringResource("\(hours) h later", table: "CardTimeline", bundle: #bundle)
                : LocalizedStringResource("\(days) days later", table: "CardTimeline", bundle: #bundle)
            return text.string(in: locale)
        }
    }

    /// TimelineLayout lays out the body of a timeline card: the column of the times, the rail and
    /// the column of the texts.
    private struct TimelineLayout {
        let events: [TimelineCardContent.Event]
        let width: CGFloat
        let words: TimelineWords
        /// The times, laid out once.
        let times: [TextBlock]
        /// The center of the rail and of its dots.
        let railX: CGFloat
        /// Where the texts of the events start.
        let textLeft: CGFloat

        /// The share of the width the column of the times takes at most, before a time is cut.
        private static let timeShare: CGFloat = 0.3

        init(_ content: TimelineCardContent, width: CGFloat, locale: Locale) {
            events = content.events
            self.width = width
            words = TimelineWords(content.events, locale: locale)
            let times = words.times.map { time in
                TextBlock(
                    NativeText.label(time, style: .mono, color: .textSecondary),
                    width: max(width * Self.timeShare, 1), maximumLines: 1, lineBreak: .byTruncatingTail)
            }
            self.times = times
            let column = times.map(\.size.width).max() ?? 0
            railX = column + Spacing.s + Size.dot / 2
            textLeft = railX + Size.dot / 2 + Spacing.s
        }

        func layout() -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            var marks: [Mark] = []
            for (index, event) in events.enumerated() {
                if index > 0 {
                    top += Spacing.xs
                    if let later = later(before: index) {
                        marks[index - 1].isFollowedByGap = true
                        result.items.append(.text(later, origin: CGPoint(x: textLeft, y: top), clip: nil))
                        top += later.size.height + Spacing.xs
                    }
                }
                let laid = self.event(event, time: times[index], top: top)
                result.items += laid.items
                marks.append(laid.mark)
                top = laid.mark.bottom
            }
            result.items.insert(contentsOf: rail(marks), at: 0)
            result.height = top
            return result
        }

        /// The time, the dot and the texts of an event whose top is top, and where it stands on the
        /// rail.
        private func event(
            _ event: TimelineCardContent.Event, time: TextBlock, top: CGFloat
        ) -> (items: [DrawItem], mark: Mark) {
            let textWidth = max(width - textLeft, 1)
            let title = TextBlock(NativeText.label(event.title, style: .text), width: textWidth)
            let baseline = top + title.firstBaseline
            // The times end at the same place, before the rail, on the baseline of their title.
            let right = railX - Size.dot / 2 - Spacing.s
            var items: [DrawItem] = [
                .text(time, origin: CGPoint(x: right - time.size.width, y: baseline - time.firstBaseline), clip: nil)
            ]
            // The dot sits on the middle of the capitals of the title.
            let center = baseline - NativeFont.style(.text).capHeight / 2
            let dot = CGRect(x: railX - Size.dot / 2, y: center - Size.dot / 2, width: Size.dot, height: Size.dot)
            items.append(.fill(dot, radius: Size.dot / 2, color: event.status.dotColor))
            items.append(.text(title, origin: CGPoint(x: textLeft, y: top), clip: nil))
            var bottom = top + title.size.height
            if let detail = event.trimmedDetail {
                let block = TextBlock(NativeText.label(detail, style: .text, color: .textSecondary), width: textWidth)
                items.append(.text(block, origin: CGPoint(x: textLeft, y: bottom), clip: nil))
                bottom += block.size.height
            }
            if !event.links.isEmpty {
                let block = TextBlock(links(event.links), width: textWidth)
                bottom += Spacing.xxxs
                items.append(.text(block, origin: CGPoint(x: textLeft, y: bottom), clip: nil))
                bottom += block.size.height
            }
            return (items, Mark(dot: center, bottom: bottom))
        }

        /// The links of an event on one line, each through `CardBody.link`, a grey dot between two.
        private func links(_ links: [TimelineCardContent.Link]) -> NSAttributedString {
            let result = NSMutableAttributedString()
            for (index, link) in links.enumerated() {
                if index > 0 {
                    result.append(NativeText.label(" · ", style: .text, color: .textSecondary))
                }
                result.append(CardBody.link(link.label, url: link.url, style: .text))
            }
            return result
        }

        /// The grey line saying how long passed before the event at index, nil when nothing is said.
        private func later(before index: Int) -> TextBlock? {
            guard let text = words.later(before: index) else { return nil }
            return TextBlock(
                NativeText.label(text, style: .subtitle, color: .textSecondary), width: max(width - textLeft, 1),
                maximumLines: 1, selectable: false)
        }

        /// The rail between the dots, a gap around each: solid beside an event, dashed from the end
        /// of an event to the next when a long time passed between them.
        private func rail(_ marks: [Mark]) -> [DrawItem] {
            var items: [DrawItem] = []
            let line = Spacing.hairline
            let gap = Size.dot / 2 + Spacing.xxxs
            for (mark, next) in zip(marks, marks.dropFirst()) {
                let top = mark.dot + gap
                let bottom = next.dot - gap
                let solid = mark.isFollowedByGap ? min(max(mark.bottom, top), bottom) : bottom
                if solid > top {
                    let frame = CGRect(x: railX - line / 2, y: top, width: line, height: solid - top)
                    items.append(.fill(frame, radius: 0, color: .strongFill))
                }
                if bottom > solid {
                    let path = CGMutablePath()
                    path.move(to: CGPoint(x: railX, y: solid))
                    path.addLine(to: CGPoint(x: railX, y: bottom))
                    let dash = [Spacing.xxxs, Spacing.xxxs]
                    items.append(.stroke(RowPath(path), color: .strongFill, width: line, dash: dash))
                }
            }
            return items
        }
    }

    /// Mark is where an event stands on the rail: the center of its dot, the bottom of its texts,
    /// and whether a long time passed before the next one.
    private struct Mark {
        let dot: CGFloat
        let bottom: CGFloat
        var isFollowedByGap = false
    }
#endif
