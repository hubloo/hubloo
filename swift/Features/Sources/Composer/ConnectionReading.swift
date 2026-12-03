import DesignSystem
import Foundation
import Kit

/// ConnectionReading is what the line of a lost connection says of the machine of a session: its
/// name, the failures in a row, and when the next try starts.
public struct ConnectionReading: Sendable, Equatable {
    /// The failures in a row from which the line shows: a single failure is most often mended by
    /// the try that follows within half a second, and the line would only flash.
    static let firstShownAttempt = 2
    /// How far from the end of a second a date may fall and still count as that end: a timeline
    /// that ticks on the ends of the seconds lands on them give or take the rounding of dates.
    static let tolerance: TimeInterval = 0.001

    /// The name of the machine.
    public let machineName: String
    /// The failures in a row, which number the try that comes.
    public let attempt: Int
    /// When the next try starts; nil while one is underway.
    public let next: Date?

    /// The reading of state for the machine named machineName; nil while the connection is live,
    /// opening, stopped, or failed once only, and the line hides.
    public init?(_ state: ConnectionState, machineName: @autoclosure () -> String) {
        guard case .reconnecting(let attempt, let next) = state, attempt >= Self.firstShownAttempt else { return nil }
        self.machineName = machineName()
        self.attempt = attempt
        self.next = next
    }

    /// The whole seconds left at date before the next try, rounded up; nil once it is due or
    /// underway.
    public func secondsLeft(at date: Date) -> Int? {
        guard let next else { return nil }
        let seconds = Int((next.timeIntervalSince(date) - Self.tolerance).rounded(.up))
        return seconds > 0 ? seconds : nil
    }

    /// The date a timeline redrawing the line at date starts from, a whole number of seconds before
    /// the next try, so its count turns as each second ends; nil when it counts nothing down.
    public func countdownStart(at date: Date) -> Date? {
        guard let next, let seconds = secondsLeft(at: date) else { return nil }
        return next.addingTimeInterval(-TimeInterval(seconds))
    }

    /// The text of the line at date, in the language of locale: "Turing unreachable · retry 3 in
    /// 8 s" while the next try waits, "Turing unreachable · reconnecting…" once it is due.
    public func text(at date: Date, locale: Locale = .current) -> String {
        guard let seconds = secondsLeft(at: date) else {
            return String(
                localized: LocalizedStringResource(
                    "\(machineName) unreachable · reconnecting…", locale: locale, bundle: #bundle))
        }
        let countdown = Format.duration(TimeInterval(seconds), locale: locale)
        return String(
            localized: LocalizedStringResource(
                "\(machineName) unreachable · retry \(attempt) in \(countdown)", locale: locale, bundle: #bundle))
    }
}
