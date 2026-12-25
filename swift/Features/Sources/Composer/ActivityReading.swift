import DesignSystem
import Foundation
import Kit

/// ActivityReading is what the activity line shows of what the agent does: its phase, since when,
/// a detail, and whether it stalls.
public struct ActivityReading: Sendable, Equatable {
    public let phase: DesignSystem.ActivityPhase
    /// When the turn started, or the compaction of the conversation while the agent makes one: the
    /// line counts how long what it names has lasted.
    public let since: Date
    public let detail: ActivityDetail?
    /// Whether nothing moves any more: the line turns red.
    public let isStalled: Bool
    /// The call to the API the agent tries again, nil when none.
    public let retry: Hubloo_V1_ApiRetry?

    /// The reading of an activity of the service; nil when the agent is idle, and the line hides.
    public init?(_ activity: Hubloo_V1_Activity) {
        let phase: DesignSystem.ActivityPhase
        let detail: ActivityDetail?
        switch activity.phase {
        case .thinking:
            phase = .thinking
            detail = nil
        case .receiving:
            phase = .receiving
            detail = activity.outputTokens > 0 ? .received(Int(activity.outputTokens)) : nil
        case .sending:
            phase = .sending
            detail = activity.inputTokens > 0 ? .sent(Int(activity.inputTokens)) : nil
        case .tool:
            phase = .tool
            detail = activity.tool.isEmpty ? nil : .text(activity.tool)
        case .stalled:
            phase = .waiting
            detail = nil
        case .idle, .unspecified, .UNRECOGNIZED:
            return nil
        }
        let turnStart = activity.hasSince ? activity.since.date : .now
        if activity.hasRetry, activity.retry.attempt > 0 {
            // A call that failed and waits to be tried again is a stall the agent knows of.
            since = turnStart
            self.phase = .waiting
            self.detail = .text(Self.retryDetail(activity.retry))
            isStalled = true
            retry = activity.retry
            return
        }
        if activity.hasCompactingSince {
            // The agent says nothing until it is done: the line tells why, and what a stop costs.
            since = activity.compactingSince.date
            self.phase = .compacting
            self.detail = .text(String(localized: "stopping cancels it", bundle: #bundle))
            isStalled = false
            retry = nil
            return
        }
        since = turnStart
        self.phase = phase
        self.detail = detail
        isStalled = activity.phase == .stalled
        retry = nil
    }

    /// The reading of an agent on its way since a date, which said nothing yet: the line of a new
    /// session as its first message goes.
    init(startingSince since: Date) {
        self.since = since
        phase = .sending
        detail = nil
        isStalled = false
        retry = nil
    }

    /// The detail at the date now: while a retry of the API waits, it counts down the seconds left
    /// before it, as "API unreachable · retry 3/10 in 8 s".
    public func detail(at now: Date) -> ActivityDetail? {
        guard let retry, let seconds = Self.secondsLeft(before: retry, at: now) else { return detail }
        return .text(Self.retryDetail(retry, in: seconds))
    }

    /// The date the line redraws from, each second after it: a whole number of seconds before the
    /// retry of the API that waits, so its countdown turns as each second ends; the start of the
    /// turn otherwise, for the time spent. During the wait, the time spent turns up to a second
    /// late, which the countdown is worth.
    public var tick: Date {
        guard let retry, retry.hasRetryTime else { return since }
        let retryTime = retry.retryTime.date
        let wait = retryTime.timeIntervalSince(since)
        guard wait.isFinite else { return since }
        // Within the second before the start of the turn, on the fraction of a second of the retry:
        // counted from since, the date stays exact however far off the retry is.
        return since.addingTimeInterval(wait.truncatingRemainder(dividingBy: 1) - 1)
    }

    /// The longest wait the line counts down or names: a time further off is a time the service got
    /// wrong, which the line leaves out.
    static let longestWait: TimeInterval = 86_400

    /// The whole seconds left before retry, rounded up; nil once it is due or when the agent did not
    /// say when it comes.
    static func secondsLeft(before retry: Hubloo_V1_ApiRetry, at now: Date) -> Int? {
        guard retry.hasRetryTime else { return nil }
        // A tick lands on the whole second it was scheduled for, which rounding a sum of dates may
        // put a hair before it: the tolerance keeps that second from counting twice.
        let left = retry.retryTime.date.timeIntervalSince(now) - 0.05
        guard left > 0, left <= longestWait else { return nil }
        return Int(left.rounded(.up))
    }

    /// The detail of a call to the API the agent tries again: why the last one failed, and which
    /// try comes, as "API overloaded · HTTP 529 · retry 3/10", with the time left before it when
    /// given, as "retry 3/10 in 8 s".
    static func retryDetail(_ retry: Hubloo_V1_ApiRetry, in seconds: Int? = nil) -> String {
        (causes(of: retry) + [attempt(of: retry, in: seconds)]).joined(separator: " · ")
    }

    /// Which try comes, and in how long when given.
    private static func attempt(of retry: Hubloo_V1_ApiRetry, in seconds: Int?) -> String {
        let attempt = Int(retry.attempt)
        let maxRetries = Int(retry.maxRetries)
        guard let seconds else {
            return maxRetries > 0
                ? String(localized: "retry \(attempt)/\(maxRetries)", bundle: #bundle)
                : String(localized: "retry \(attempt)", bundle: #bundle)
        }
        let wait = Format.duration(TimeInterval(seconds))
        return maxRetries > 0
            ? String(localized: "retry \(attempt)/\(maxRetries) in \(wait)", bundle: #bundle)
            : String(localized: "retry \(attempt) in \(wait)", bundle: #bundle)
    }

    /// Why the last try failed: the API silent for too long, or the kind of the failure, then the
    /// HTTP status the API answered.
    private static func causes(of retry: Hubloo_V1_ApiRetry) -> [String] {
        var causes: [String] = []
        let waited = retry.hasNoResponseAfter ? retry.noResponseAfter.timeInterval : 0
        if waited > 0, waited <= longestWait {
            let waited = Format.duration(waited)
            causes.append(String(localized: "no answer from the API after \(waited)", bundle: #bundle))
        } else if let cause = cause(of: retry.kind) {
            causes.append(cause)
        }
        if retry.httpStatus > 0 {
            // The status reads the same in every language.
            causes.append("HTTP \(retry.httpStatus)")
        }
        return causes
    }

    private static func cause(of kind: Hubloo_V1_ApiErrorKind) -> String? {
        switch kind {
        case .network: String(localized: "API unreachable", bundle: #bundle)
        case .authentication: String(localized: "authentication refused", bundle: #bundle)
        case .rateLimit: String(localized: "too many requests", bundle: #bundle)
        case .overloaded: String(localized: "API overloaded", bundle: #bundle)
        case .server: String(localized: "API error", bundle: #bundle)
        case .promptTooLong: String(localized: "conversation too long", bundle: #bundle)
        case .billing: String(localized: "not enough credit", bundle: #bundle)
        case .modelNotFound: String(localized: "model not found", bundle: #bundle)
        case .unspecified, .UNRECOGNIZED: nil
        }
    }
}

/// SessionActivity says what a session is doing, for the composer.
public enum SessionActivity {
    /// Whether the agent of a session in the given state is busy: a message then waits in the queue
    /// and the round button stops the agent.
    public static func isBusy(_ state: Hubloo_V1_SessionState) -> Bool {
        state == .working || state == .starting
    }
}
