import Foundation

/// SyncPolicy holds the delays of a MachineConnection.
public struct SyncPolicy: Sendable {
    /// How often a Ping goes out on a quiet connection.
    public var heartbeat: Duration = .seconds(15)
    /// How many Pings may go unanswered before the connection counts as dead.
    public var missedPongs = 2
    /// How long the service may take to open the stream and say Hello.
    public var handshakeTimeout: Duration = .seconds(10)
    /// How long a live connection may stay silent after a probe, once the app asked to reconnect.
    public var probeTimeout: Duration = .seconds(5)
    /// The delay before the first retry; it doubles with each failure.
    public var backoffBase: Duration = .milliseconds(500)
    /// The longest delay between two retries.
    public var backoffCap: Duration = .seconds(30)
    /// How many Pings go out for one that asks for the fingerprint of the state, the very first
    /// Ping being one of them. Each fingerprint that differs again in a row doubles it, up to
    /// sixteen times.
    public var fingerprintEvery = 4

    public init() {}

    /// The delay before retry attempt: exponential, capped, and jittered over its upper half so the
    /// clients of a restarted service do not come back all at once. random is in 0..<1.
    public func backoff(attempt: Int, random: Double) -> Duration {
        let exponential = backoffBase * Double(1 << min(max(attempt - 1, 0), 20))
        return min(exponential, backoffCap) * (0.5 + random / 2)
    }
}
