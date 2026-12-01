import Foundation

/// ServiceSignals is what the app knows of the service besides its probes.
public struct ServiceSignals: Equatable, Sendable {
    /// Whether the event stream of the service is live: the service answers it every few seconds.
    public var streamLive: Bool
    /// Whether the app is in front.
    public var active: Bool

    public init(streamLive: Bool, active: Bool) {
        self.streamLive = streamLive
        self.active = active
    }
}

/// ServicePolling says how often the monitor asks the service of this Mac whether it answers. Each
/// probe opens a connection and reads the machine: it runs often only while the service is down,
/// starting or missed a probe, and rarely while the live stream already shows it answers.
public struct ServicePolling: Equatable, Sendable {
    /// The pace while the service is down or starting, and the tick at which the monitor looks at
    /// the signals between two probes.
    public var fast: Duration
    /// The pace of a running service whose stream is not live: it may be going down.
    public var running: Duration
    /// The pace of a running service whose stream is live, with the app in front.
    public var live: Duration
    /// The pace of a running service with the app in the background.
    public var background: Duration

    public init(
        fast: Duration = .seconds(2), running: Duration = .seconds(10), live: Duration = .seconds(30),
        background: Duration = .seconds(120)
    ) {
        self.fast = fast
        self.running = running
        self.live = live
        self.background = background
    }

    /// The pause before the next probe of a service in health, which missed the probes before
    /// this one when missed is true.
    public func interval(health: ServiceHealth, missed: Bool, signals: ServiceSignals) -> Duration {
        guard case .running = health, !missed else { return fast }
        guard signals.active else { return background }
        return signals.streamLive ? live : running
    }
}
