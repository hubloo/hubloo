#if os(macOS)
    import AppKit
    import Synchronization

    extension ConversationLayouts {
        /// The widths of the clocks laid out, by their limit and the size of their text: a line that
        /// runs is laid out again as the conversation changes, its clock as wide each time.
        private static let clockWidths = Mutex<[ClockWidthKey: CGFloat]>([:])

        private struct ClockWidthKey: Hashable {
            let limit: TimeInterval?
            let size: CGFloat
        }

        /// The text of the clock of something running, in a label whose digits take one width.
        static func clockText(_ label: String, color: NativeColor) -> NSAttributedString {
            NSAttributedString(
                string: label,
                attributes: [.font: NativeFont.digits(.heading, weight: .regular), .foregroundColor: color.nsColor])
        }

        /// The clock of something running laid out as one line.
        static func clockBlock(_ label: String, color: NativeColor) -> TextBlock {
            TextBlock(clockText(label, color: color), width: 10_000, maximumLines: 1, selectable: false)
        }

        /// The room the clock of something running keeps: its widest label, so it never runs over
        /// what follows it as it counts on, nor moves what comes before it.
        static func clockWidth(_ clock: RunningClock) -> CGFloat {
            let key = ClockWidthKey(limit: clock.limit, size: TextStyle.heading.size)
            if let width = clockWidths.withLock({ $0[key] }) { return width }
            let width =
                RunningClock.widestElapsed.map {
                    clockBlock(Format.running($0, limit: clock.limit), color: .textSecondary).size.width
                }.max() ?? 0
            clockWidths.withLock { $0[key] = width }
            return width
        }

        /// The clock of something running and the room it keeps, after a gap, out of the room of a
        /// line: only where the text before it keeps as much room as the clock, so a narrow line
        /// shows what runs rather than for how long.
        static func fittingClock(
            _ clock: RunningClock?, room: CGFloat, gap: CGFloat
        ) -> (clock: RunningClock, width: CGFloat)? {
            guard let clock else { return nil }
            let width = clockWidth(clock)
            return room - gap - width >= width ? (clock, width) : nil
        }
    }
#endif
