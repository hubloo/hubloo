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
    /// The probes a service that never answered gets before it is registered again: long enough
    /// for a first start that macOS scans or that migrates a database.
    static let repairProbes = 30

    /// What the app shows of the service.
    public private(set) var health: ServiceHealth = .installing {
        didSet { if health != .unreachable { unreachableReason = nil } }
    }
    /// Why the service is unreachable, in words for the user, when the app knows: nil otherwise.
    public private(set) var unreachableReason: String?
    /// The registration of the service with launchd.
    public let setup: ServiceSetup

    /// What the app knows of the service besides the probes, read before each pause: the app sets
    /// it once the store exists.
    @ObservationIgnored public var signals: @MainActor () -> ServiceSignals = {
        ServiceSignals(streamLive: false, active: true)
    }

    private let probe: @Sendable () async -> MachineIdentity?
    private let diagnose: @Sendable () -> String?
    private let timeout: Duration
    private let sleep: (@Sendable (Duration) async throws -> Void)?
    private var silentProbes = 0
    private var answered = false
    private var registeredAgain = false

    /// A monitor installing the service through setup, asking it who it is with probe, which
    /// answers nil when the service is silent. A probe that takes longer than timeout counts as
    /// silence. diagnose says why a service is unreachable, when it can tell. sleep waits between
    /// the probes: the app passes the clock of Kit, which this package stays off; without one, the
    /// monitor calls Task.sleep itself rather than store a closure of its own.
    public init(
        setup: ServiceSetup, timeout: Duration = .seconds(1),
        diagnose: @escaping @Sendable () -> String? = { nil },
        sleep: (@Sendable (Duration) async throws -> Void)? = nil,
        probe: @escaping @Sendable () async -> MachineIdentity?
    ) {
        self.setup = setup
        self.timeout = timeout
        self.sleep = sleep
        self.diagnose = diagnose
        self.probe = probe
    }

    /// Shows the service unreachable, with the reason diagnose gives.
    private func unreachable() {
        health = .unreachable
        unreachableReason = diagnose()
    }

    /// Installs the service, then checks it at the pace of polling until cancelled. Between two
    /// probes it looks at the signals every fast tick, and asks at once when they changed: a stream
    /// that broke, or the app back in front.
    public func run(polling: ServicePolling = ServicePolling()) async {
        await setup.install()
        while !Task.isCancelled {
            await check()
            guard await pause(polling) else { return }
        }
    }

    /// Waits until the next probe is due, or the signals changed; false once cancelled.
    private func pause(_ polling: ServicePolling) async -> Bool {
        let probed = signals()
        var waited = Duration.zero
        while true {
            do {
                if let sleep {
                    try await sleep(polling.fast)
                } else {
                    try await Task.sleep(for: polling.fast)
                }
            } catch {
                return false
            }
            waited += polling.fast
            let now = signals()
            if now != probed || waited >= polling.interval(health: health, missed: silentProbes > 0, signals: now) {
                return true
            }
        }
    }

    /// Asks the service once. A service that answers runs, whatever launchd says: it may have been
    /// started by hand.
    public func check() async {
        if let machine = await Self.ask(probe, within: timeout) {
            silentProbes = 0
            answered = true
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
            unreachable()
        case .enabled:
            silentProbes += 1
            await silent()
        }
    }

    /// Weighs one more silent probe of an enabled service.
    private func silent() async {
        if case .running = health {
            if silentProbes <= Self.missedProbes { return }
        } else if silentProbes <= Self.startupProbes {
            if health != .unreachable { health = .installing }
            return
        }
        unreachable()
        if await setup.isRebuilt {
            await registerAgain(install: true)
        } else if !answered && !registeredAgain && silentProbes > Self.repairProbes {
            registeredAgain = true
            await registerAgain(install: false)
        }
    }

    /// Registers the service again. A service that answered once this launch is only registered
    /// again for a build rebuilt meanwhile: a stall must not stop its sessions. One that never
    /// answered is registered again once, late: launchd may hold a job it will never start while
    /// it says the job is enabled, such as one booted out by hand or one whose code it refused.
    private func registerAgain(install: Bool) async {
        silentProbes = 0
        health = .installing
        if install {
            await setup.install()
        } else {
            await setup.registerAgain()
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
