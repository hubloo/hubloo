import Foundation
import Observation

/// MachineIdentity is what the service of a machine says about itself.
public struct MachineIdentity: Equatable, Sendable {
    /// The name of the machine.
    public var name: String
    /// The build of its service.
    public var version: String

    public init(name: String, version: String) {
        self.name = name
        self.version = version
    }
}

/// ServiceHealth is what the app shows of the service of this Mac.
public enum ServiceHealth: Equatable, Sendable {
    /// Being registered, or starting.
    case installing
    /// Waiting for the user to allow it in System Settings.
    case requiresApproval
    /// Answering, with the identity it gave.
    case running(MachineIdentity)
    /// Registered but silent, or refused by macOS.
    case unreachable
}

/// ServiceMonitor installs the service of this Mac, then keeps asking it whether it answers.
@MainActor
@Observable
public final class ServiceMonitor {
    /// The probes a freshly enabled service gets to answer before it counts as unreachable.
    static let startupProbes = 3
    /// The probes a running service may miss before it counts as unreachable.
    static let missedProbes = 1

    /// What the app shows of the service.
    public private(set) var health: ServiceHealth = .installing
    /// The registration of the service with launchd.
    public let setup: ServiceSetup

    private let probe: @Sendable () async -> MachineIdentity?
    private let timeout: Duration
    private var silentProbes = 0

    /// A monitor installing the service through setup, asking it who it is with probe, which
    /// answers nil when the service is silent. A probe that takes longer than timeout counts as
    /// silence.
    public init(
        setup: ServiceSetup, timeout: Duration = .seconds(1),
        probe: @escaping @Sendable () async -> MachineIdentity?
    ) {
        self.setup = setup
        self.timeout = timeout
        self.probe = probe
    }

    /// Installs the service, then checks it every interval until cancelled.
    public func run(every interval: Duration = .seconds(2)) async {
        await setup.install()
        while !Task.isCancelled {
            await check()
            try? await Task.sleep(for: interval)
        }
    }

    /// Asks the service once. A service that answers runs, whatever launchd says: it may have been
    /// started by hand.
    public func check() async {
        if let machine = await Self.ask(probe, within: timeout) {
            silentProbes = 0
            health = .running(machine)
            return
        }
        switch setup.state {
        case .installing:
            health = .installing
        case .requiresApproval:
            silentProbes = 0
            health = .requiresApproval
        case .failed:
            health = .unreachable
        case .enabled:
            silentProbes += 1
            if case .running = health {
                if silentProbes > Self.missedProbes { health = .unreachable }
            } else if silentProbes > Self.startupProbes {
                health = .unreachable
            } else if health != .unreachable {
                health = .installing
            }
        }
    }

    /// The answer of probe, or nil once timeout has passed. A hung service may never answer nor
    /// heed the cancellation, so the probe runs apart and is left behind rather than awaited.
    nonisolated static func ask(
        _ probe: @escaping @Sendable () async -> MachineIdentity?, within timeout: Duration
    ) async -> MachineIdentity? {
        await withCheckedContinuation { continuation in
            let answer = Answer(continuation)
            let asking = Task { answer.give(await probe()) }
            Task {
                try? await Task.sleep(for: timeout)
                asking.cancel()
                answer.give(nil)
            }
        }
    }
}

/// Resumes a continuation with the first answer given, and ignores the others.
private final class Answer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<MachineIdentity?, Never>?

    init(_ continuation: CheckedContinuation<MachineIdentity?, Never>) {
        self.continuation = continuation
    }

    func give(_ machine: MachineIdentity?) {
        let waiting = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: machine)
    }
}
