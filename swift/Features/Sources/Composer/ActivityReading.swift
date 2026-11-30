import DesignSystem
import Foundation
import Kit

/// ActivityReading is what the activity line shows of what the agent does: its phase, since when,
/// a detail, and whether it stalls.
public struct ActivityReading: Sendable, Equatable {
    public let phase: DesignSystem.ActivityPhase
    /// When the turn started.
    public let since: Date
    public let detail: ActivityDetail?
    /// Whether nothing moves any more: the line turns red.
    public let isStalled: Bool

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
        since = activity.hasSince ? activity.since.date : .now
        if activity.hasRetry, activity.retry.attempt > 0 {
            // A call that failed and waits to be tried again is a stall the agent knows of.
            self.phase = .waiting
            self.detail = .text(Self.retryDetail(activity.retry))
            isStalled = true
            return
        }
        self.phase = phase
        self.detail = detail
        isStalled = activity.phase == .stalled
    }

    /// The detail of a call to the API the agent tries again: why the last one failed, and which
    /// try comes, as "API injoignable · nouvelle tentative 3/10".
    static func retryDetail(_ retry: Hubloo_V1_ApiRetry) -> String {
        let attempt =
            retry.maxRetries > 0
            ? "nouvelle tentative \(retry.attempt)/\(retry.maxRetries)" : "nouvelle tentative \(retry.attempt)"
        guard let cause = cause(of: retry.kind) else { return attempt }
        return "\(cause) · \(attempt)"
    }

    private static func cause(of kind: Hubloo_V1_ApiErrorKind) -> String? {
        switch kind {
        case .network: "API injoignable"
        case .authentication: "authentification refusée"
        case .rateLimit: "trop de requêtes"
        case .overloaded: "API surchargée"
        case .server: "erreur de l’API"
        case .promptTooLong: "conversation trop longue"
        case .billing: "crédit insuffisant"
        case .modelNotFound: "modèle introuvable"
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
