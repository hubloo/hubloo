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
        isStalled = activity.phase == .stalled
        since = activity.hasSince ? activity.since.date : .now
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
