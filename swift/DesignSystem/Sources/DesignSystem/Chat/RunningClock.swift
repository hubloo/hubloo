import Foundation

/// RunningClock is how long something has run: the conversation writes it beside the spinner of a
/// tool or a sub-agent that runs past a few seconds, with the time it is allowed when it has a
/// limit, and counts on every second.
public struct RunningClock: Hashable, Sendable {
    /// How long something runs before its clock shows: most tools end sooner, and a count that
    /// flashes for a second says nothing.
    public static let delay: TimeInterval = 5

    /// When it started.
    public var start: Date
    /// How long it may run before it is stopped, nil when nothing stops it.
    public var limit: TimeInterval?

    /// The clock of something started at start, allowed limit.
    public init(start: Date, limit: TimeInterval? = nil) {
        self.start = start
        self.limit = limit
    }

    /// What the clock writes at a moment: nothing before the delay, then "12 s (2 min)".
    public func label(at now: Date, locale: Locale = .current) -> String? {
        let elapsed = now.timeIntervalSince(start)
        guard elapsed >= Self.delay else { return nil }
        return Format.running(elapsed, limit: limit, locale: locale)
    }

    /// The first moment after now its label may change: the end of the delay, then each whole
    /// second since the start, which the label counts, and each whole minute past ten, where it
    /// drops the seconds.
    public func nextChange(after now: Date) -> Date {
        let elapsed = now.timeIntervalSince(start)
        guard elapsed >= Self.delay else { return start.addingTimeInterval(Self.delay) }
        let step: TimeInterval = elapsed >= Self.minutesFrom ? 60 : 1
        return start.addingTimeInterval(((elapsed / step).rounded(.down) + 1) * step)
    }

    /// The running time past which the label counts whole minutes, as Format.duration writes it.
    static let minutesFrom: TimeInterval = 600

    /// The running times whose labels are the widest a clock writes, in seconds: "9 min 59 s",
    /// past which the seconds drop, then the longest minutes and hours. The row keeps room for the
    /// widest of them, so the clock never runs over what follows it.
    static let widestElapsed: [TimeInterval] = [599, 3599, 99 * 3600 + 59 * 60]
}
