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
}

/// TimelineCardContent is what a timeline card shows: events in the order they happened.
public struct TimelineCardContent: Sendable, Hashable {
    /// Event is one event of a timeline.
    public struct Event: Sendable, Hashable {
        /// When it happened, written for the reader ("14:02"); empty when it is not known.
        public var time: String
        /// The instant it happened, which tells how long passed between two events; nil when it is
        /// not known.
        public var date: Date?
        /// What happened, in a few words.
        public var title: String
        /// More about it, in plain text; nil for nothing.
        public var detail: String?
        public var status: TimelineTone
        /// The links it shows under its text.
        public var links: [Link]

        public init(
            time: String, date: Date? = nil, title: String, detail: String? = nil, status: TimelineTone = .neutral,
            links: [Link] = []
        ) {
            self.time = time
            self.date = date
            self.title = title
            self.detail = detail
            self.status = status
            self.links = links
        }
    }

    /// Link is a link an event shows: its text, and the address a click opens.
    public struct Link: Sendable, Hashable {
        public var label: String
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
        /// column on the left of the rail, and its title on the right, its detail in grey and its
        /// links, written as the links of a message, under it. Two events more than two hours apart
        /// have a grey line between them saying how long passed, the rail dashed beside it.
        public static func timelineBody(_ content: TimelineCardContent, width: CGFloat, locale: Locale) -> RowLayout {
            TimelineLayout(content, width: width, locale: locale).layout()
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

    /// TimelineLayout lays out the body of a timeline card: the column of the times, the rail and
    /// the column of the texts.
    private struct TimelineLayout {
        let events: [TimelineCardContent.Event]
        let width: CGFloat
        let locale: Locale
        /// The times, laid out once, nil for an event whose time is not known.
        let times: [TextBlock?]
        /// The center of the rail and of its dots.
        let railX: CGFloat
        /// Where the texts of the events start.
        let textLeft: CGFloat

        /// The share of the width the column of the times takes at most, before a time is cut.
        private static let timeShare: CGFloat = 0.3

        init(_ content: TimelineCardContent, width: CGFloat, locale: Locale) {
            events = content.events
            self.width = width
            self.locale = locale
            let times = content.events.map { event -> TextBlock? in
                guard !event.time.isEmpty else { return nil }
                return TextBlock(
                    NativeText.label(event.time, style: .mono, color: .textSecondary),
                    width: max(width * Self.timeShare, 1), maximumLines: 1, lineBreak: .byTruncatingTail)
            }
            self.times = times
            let column = times.compactMap { $0?.size.width }.max() ?? 0
            railX = (column > 0 ? column + Spacing.s : 0) + Size.dot / 2
            textLeft = railX + Size.dot / 2 + Spacing.s
        }

        func layout() -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            var marks: [Mark] = []
            for (index, event) in events.enumerated() {
                if index > 0 {
                    top += Spacing.xs
                    if let later = later(from: events[index - 1], to: event) {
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
            _ event: TimelineCardContent.Event, time: TextBlock?, top: CGFloat
        ) -> (items: [DrawItem], mark: Mark) {
            let textWidth = max(width - textLeft, 1)
            let title = TextBlock(NativeText.label(event.title, style: .text), width: textWidth)
            let baseline = top + title.firstBaseline
            var items: [DrawItem] = []
            if let time {
                // The times end at the same place, before the rail, on the baseline of their title.
                let right = railX - Size.dot / 2 - Spacing.s
                let origin = CGPoint(x: right - time.size.width, y: baseline - time.firstBaseline)
                items.append(.text(time, origin: origin, clip: nil))
            }
            // The dot sits on the middle of the capitals of the title.
            let center = baseline - NativeFont.style(.text).capHeight / 2
            let dot = CGRect(x: railX - Size.dot / 2, y: center - Size.dot / 2, width: Size.dot, height: Size.dot)
            items.append(.fill(dot, radius: Size.dot / 2, color: event.status.dotColor))
            items.append(.text(title, origin: CGPoint(x: textLeft, y: top), clip: nil))
            var bottom = top + title.size.height
            if let detail = event.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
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

        /// The links of an event on one line, as the links of a message, a grey dot between two.
        private func links(_ links: [TimelineCardContent.Link]) -> NSAttributedString {
            let result = NSMutableAttributedString()
            for (index, link) in links.enumerated() {
                if index > 0 {
                    result.append(NativeText.label(" · ", style: .text, color: .textSecondary))
                }
                let label = NSMutableAttributedString(
                    attributedString: NativeText.label(link.label, style: .text, color: .accentText))
                label.addAttribute(.link, value: link.url, range: NSRange(location: 0, length: label.length))
                result.append(label)
            }
            return result
        }

        /// The grey line saying how long passed between two events, nil when they are close or a
        /// time is not known.
        private func later(from previous: TimelineCardContent.Event, to next: TimelineCardContent.Event) -> TextBlock? {
            guard let start = previous.date, let end = next.date else { return nil }
            let interval = end.timeIntervalSince(start)
            guard interval.isFinite, interval > ConversationLayouts.timelineLongGap else { return nil }
            // Past two days, hours read worse than days.
            let hours = Int((min(interval, Format.longestInterval) / 3600).rounded())
            let days = Int((Double(hours) / 24).rounded())
            let text =
                hours < 48
                ? LocalizedStringResource("\(hours) h later", table: "CardTimeline", bundle: #bundle)
                : LocalizedStringResource("\(days) days later", table: "CardTimeline", bundle: #bundle)
            return TextBlock(
                NativeText.label(text.string(in: locale), style: .subtitle, color: .textSecondary),
                width: max(width - textLeft, 1), maximumLines: 1, selectable: false)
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
