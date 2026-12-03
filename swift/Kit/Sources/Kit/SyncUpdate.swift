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

/// ConnectionFailure is why the stream of a machine last failed to open, for the UI to tell a machine
/// to pair again from one out of reach.
public enum ConnectionFailure: Sendable, Equatable {
    /// keyRefused is a machine that refuses the key of the person, or a person without a key: pairing
    /// again gives them one.
    case keyRefused
    /// untrusted is a machine that does not prove the key pinned at pairing.
    case untrusted
    /// unreachable is anything else: no network, the service down, a timeout.
    case unreachable

    /// Creates the failure error says.
    public init(_ error: any Error) {
        switch error as? RemoteMachineError {
        case .keyRefused, .noPersonKey, .keyNotKept: self = .keyRefused
        case .serverKeyMismatch, .serverProofMismatch, .invalidServerKeys: self = .untrusted
        default: self = .unreachable
        }
    }
}

/// SyncUpdate is what a MachineConnection hands its owner, in the order it must be applied.
public enum SyncUpdate: Sendable {
    /// The connection state changed.
    case state(ConnectionState)
    /// The stream failed to open, for the reason given.
    case failure(ConnectionFailure)
    /// The service opened the stream.
    case hello(Hubloo_V1_Hello)
    /// The sessions were reloaded: they replace those known, and the stream resumes after cursor.
    case reload(sessions: [Hubloo_V1_Session], cursor: Int64)
    /// A durable event, in sequence.
    case event(Hubloo_V1_Event)
    /// A passing event.
    case live(Hubloo_V1_LiveEvent)
}
