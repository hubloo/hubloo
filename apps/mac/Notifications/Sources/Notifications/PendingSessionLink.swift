import Foundation

/// PendingSessionLink is a session link the app received before its store held that session: a
/// click on a notification may launch the app, and the link then arrives before the sessions load.
/// It waits for the session until the store has loaded its sessions without it, or until its
/// deadline, so a link to a session that no longer exists never opens later by surprise. The store
/// loads the sessions not archived alone: a session it still does not hold then, such as one
/// archived when its pull request merged, is asked for once before the link is dropped.
public struct PendingSessionLink: Sendable, Equatable {
    /// Outcome is what the app does with the link now.
    public enum Outcome: Sendable, Equatable {
        /// Open the session.
        case open(String)
        /// Keep the link until the store changes or the deadline passes.
        case wait
        /// Ask the services for the session, which the store reads on demand, then resolve the link
        /// again, asked.
        case fetch(String)
        /// Forget the link.
        case drop
    }

    /// How long a link waits for its session.
    public static let timeout: Duration = .seconds(10)

    /// The session the link names.
    public let sessionID: String
    /// When the link stops waiting.
    public let deadline: ContinuousClock.Instant
    /// Whether the services were asked for the session already.
    public var asked = false

    /// Creates a link to sessionID that waits until deadline.
    public init(sessionID: String, deadline: ContinuousClock.Instant) {
        self.sessionID = sessionID
        self.deadline = deadline
    }

    /// The outcome of the link at now: isKnown tells whether the store holds the session, isLoaded
    /// whether the store has loaded the sessions of every machine it follows.
    public func resolve(isKnown: Bool, isLoaded: Bool, now: ContinuousClock.Instant) -> Outcome {
        if isKnown { return .open(sessionID) }
        if now >= deadline { return .drop }
        if isLoaded { return asked ? .drop : .fetch(sessionID) }
        return .wait
    }
}
