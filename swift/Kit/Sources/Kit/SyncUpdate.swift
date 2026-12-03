import Foundation

/// ConnectionState is how the app stands with the stream of a machine, for the UI.
public enum ConnectionState: Sendable, Equatable {
    /// Opening the stream, nothing failed yet.
    case connecting
    /// Subscribed: the events arrive as they happen.
    case live
    /// The stream broke or could not open. attempt counts the failures in a row, which a retry the
    /// app asks for keeps counting; next is when the next try starts, nil while one is underway.
    case reconnecting(attempt: Int, next: Date?)
    /// Not trying: stopped, or never started.
    case offline
}

/// SyncUpdate is what a MachineConnection hands its owner, in the order it must be applied.
public enum SyncUpdate: Sendable {
    /// The connection state changed.
    case state(ConnectionState)
    /// The service opened the stream.
    case hello(Hubloo_V1_Hello)
    /// The sessions were reloaded: they replace those known, and the stream resumes after cursor.
    case reload(sessions: [Hubloo_V1_Session], cursor: Int64)
    /// A durable event, in sequence.
    case event(Hubloo_V1_Event)
    /// A passing event.
    case live(Hubloo_V1_LiveEvent)
}
