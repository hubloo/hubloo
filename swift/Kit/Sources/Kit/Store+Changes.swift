import Foundation

/// SessionChange is one change of a session in the Store, for what reacts to the moment a session
/// changes rather than to its state, such as the notifications.
public struct SessionChange: Sendable, Equatable {
    /// The machine the session runs on.
    public let machineID: String
    /// The session before the change; nil when the store did not hold it.
    public let previous: Hubloo_V1_Session?
    /// The session after the change; nil when the store forgot it.
    public let current: Hubloo_V1_Session?
    /// Whether the change happens now: false when it catches up, from a reload or a replay of the
    /// events missed while the app was away.
    public let live: Bool

    public init(machineID: String, previous: Hubloo_V1_Session?, current: Hubloo_V1_Session?, live: Bool) {
        self.machineID = machineID
        self.previous = previous
        self.current = current
        self.live = live
    }

    /// The identifier of the session.
    public var sessionID: String { current?.id ?? previous?.id ?? "" }
}

extension Store {
    /// The changes of the sessions from now on, in the order the store applies them, until the task
    /// reading them is cancelled.
    public func sessionChanges() -> AsyncStream<SessionChange> {
        lastObserver += 1
        let observer = lastObserver
        let (stream, continuation) = AsyncStream.makeStream(of: SessionChange.self)
        changeObservers[observer] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.changeObservers[observer] = nil }
        }
        return stream
    }

    func publish(_ change: SessionChange) {
        for observer in changeObservers.values {
            observer.yield(change)
        }
    }
}
