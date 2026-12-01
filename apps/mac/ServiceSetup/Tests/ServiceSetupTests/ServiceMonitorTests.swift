import Foundation
import Synchronization
import Testing

@testable import ServiceSetup

/// A service that never answers, nor heeds the cancellation.
final class HungProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<MachineIdentity?, Never>] = []

    func callAsFunction() async -> MachineIdentity? {
        await withCheckedContinuation { continuation in
            lock.withLock { waiting.append(continuation) }
        }
    }
}

/// A service that accepts a connection for each probe and never answers, the way the transport of
/// the app behaves against a hung service: the connection stays open until its task is cancelled.
final class HangingConnections: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    /// The connections still open.
    var open: Int {
        lock.withLock { count }
    }

    func callAsFunction() async -> MachineIdentity? {
        lock.withLock { count += 1 }
        defer { lock.withLock { count -= 1 } }
        try? await Task.sleep(for: .seconds(3600))
        return nil
    }
}

/// The answers of a service in memory.
final class FakeProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: MachineIdentity?

    func answer(_ machine: MachineIdentity?) {
        lock.withLock { answer = machine }
    }

    func callAsFunction() -> MachineIdentity? {
        lock.withLock { answer }
    }
}

@MainActor
struct ServiceMonitorTests {
    let mac = MachineIdentity(name: "Mac de Maxime", version: "abc1234")

    func monitor(_ installer: FakeInstaller, _ probe: FakeProbe) -> ServiceMonitor {
        let setup = ServiceSetup(installer: installer, record: FakeRecord(), build: "1.0 (1)")
        return ServiceMonitor(setup: setup) { probe() }
    }

    func runningMonitor(_ probe: FakeProbe) async -> ServiceMonitor {
        probe.answer(mac)
        let monitor = monitor(FakeInstaller(status: .notRegistered), probe)
        await monitor.setup.install()
        await monitor.check()
        return monitor
    }

    @Test func runsWhenTheServiceAnswers() async {
        let probe = FakeProbe()
        probe.answer(mac)
        let monitor = monitor(FakeInstaller(status: .notRegistered), probe)
        await monitor.setup.install()

        await monitor.check()

        #expect(monitor.health == .running(mac))
    }

    @Test func runsWhenAServiceStartedByHandAnswers() async {
        let installer = FakeInstaller(status: .notFound)
        installer.statusAfterRegister = .notFound
        installer.registerError = FakeError()
        let probe = FakeProbe()
        probe.answer(mac)
        let monitor = monitor(installer, probe)
        await monitor.setup.install()

        await monitor.check()

        #expect(monitor.health == .running(mac))
    }

    @Test func givesAFreshServiceTimeToStart() async {
        let probe = FakeProbe()
        let monitor = monitor(FakeInstaller(status: .notRegistered), probe)
        await monitor.setup.install()

        for _ in 0..<ServiceMonitor.startupProbes {
            await monitor.check()
            #expect(monitor.health == .installing)
        }
        await monitor.check()

        #expect(monitor.health == .unreachable)
    }

    @Test func saysWhyTheServiceIsUnreachableWhenItCanTell() async {
        let probe = FakeProbe()
        probe.answer(mac)
        let setup = ServiceSetup(
            installer: FakeInstaller(status: .notRegistered), record: FakeRecord(), build: "1.0 (1)")
        let monitor = ServiceMonitor(
            setup: setup, diagnose: { "Le socket n’appartient pas à ce compte" }, probe: { probe() })
        await setup.install()
        await monitor.check()
        #expect(monitor.unreachableReason == nil)

        probe.answer(nil)
        for _ in 0...ServiceMonitor.missedProbes {
            await monitor.check()
        }
        #expect(monitor.health == .unreachable)
        #expect(monitor.unreachableReason == "Le socket n’appartient pas à ce compte")
        probe.answer(mac)
        await monitor.check()

        #expect(monitor.unreachableReason == nil)
    }

    @Test func toleratesOneMissedProbe() async {
        let probe = FakeProbe()
        let monitor = await runningMonitor(probe)

        probe.answer(nil)
        await monitor.check()
        #expect(monitor.health == .running(mac))
        await monitor.check()

        #expect(monitor.health == .unreachable)
    }

    @Test func neverRestartsARunningServiceThatStalls() async {
        let installer = FakeInstaller(status: .notRegistered)
        let probe = FakeProbe()
        probe.answer(mac)
        let monitor = monitor(installer, probe)
        await monitor.setup.install()
        await monitor.check()

        probe.answer(nil)
        for _ in 0...ServiceMonitor.repairProbes + 1 {
            await monitor.check()
        }
        #expect(monitor.health == .unreachable)
        probe.answer(mac)
        await monitor.check()

        #expect(installer.calls == [.register])
        #expect(monitor.health == .running(mac))
    }

    @Test func registersAgainAServiceRebuiltWhileTheAppRuns() async {
        let installer = FakeInstaller(status: .notRegistered)
        let probe = FakeProbe()
        probe.answer(mac)
        let build = Mutex("1.0 (1) aa")
        let setup = ServiceSetup(installer: installer, record: FakeRecord()) { build.withLock { $0 } }
        let monitor = ServiceMonitor(setup: setup) { probe() }
        await setup.install()
        await monitor.check()

        build.withLock { $0 = "1.0 (1) bb" }
        probe.answer(nil)
        for _ in 0...ServiceMonitor.missedProbes {
            await monitor.check()
        }

        #expect(installer.calls == [.register, .unregister, .register])
        #expect(monitor.health == .installing)
        #expect(await !setup.isRebuilt)
    }

    @Test func registersAgainOnceAServiceThatNeverAnswers() async {
        let installer = FakeInstaller(status: .enabled)
        let record = FakeRecord([ServiceSetup.label: "1.0 (1)"])
        let monitor = ServiceMonitor(setup: ServiceSetup(installer: installer, record: record, build: "1.0 (1)")) {
            nil
        }
        await monitor.setup.install()

        for _ in 0..<ServiceMonitor.repairProbes {
            await monitor.check()
        }
        #expect(installer.calls.isEmpty)
        await monitor.check()
        #expect(installer.calls == [.unregister, .register])
        #expect(monitor.health == .installing)

        for _ in 0...ServiceMonitor.repairProbes + 1 {
            await monitor.check()
        }

        #expect(installer.calls == [.unregister, .register])
        #expect(monitor.health == .unreachable)
    }

    @Test func runsAgainOnceAnUnreachableServiceAnswers() async {
        let probe = FakeProbe()
        let monitor = await runningMonitor(probe)
        probe.answer(nil)
        await monitor.check()
        await monitor.check()

        probe.answer(mac)
        await monitor.check()

        #expect(monitor.health == .running(mac))
    }

    @Test(.timeLimit(.minutes(1)))
    func countsAHungServiceAsSilent() async {
        let hung = HungProbe()
        let setup = ServiceSetup(
            installer: FakeInstaller(status: .notRegistered), record: FakeRecord(), build: "1.0 (1)")
        let monitor = ServiceMonitor(setup: setup, timeout: .milliseconds(20)) { await hung() }
        await setup.install()

        for _ in 0...ServiceMonitor.startupProbes {
            await monitor.check()
        }

        #expect(monitor.health == .unreachable)
    }

    @Test(.timeLimit(.minutes(1)))
    func closesTheConnectionsOfAbandonedProbes() async throws {
        let connections = HangingConnections()
        let setup = ServiceSetup(
            installer: FakeInstaller(status: .notRegistered), record: FakeRecord(), build: "1.0 (1)")
        let monitor = ServiceMonitor(setup: setup, timeout: .milliseconds(20)) { await connections() }
        await setup.install()

        for _ in 0..<10 {
            await monitor.check()
        }
        while connections.open > 0 {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(connections.open == 0)
    }

    @Test func waitsForTheApproval() async {
        let installer = FakeInstaller(status: .notRegistered)
        installer.statusAfterRegister = .requiresApproval
        let monitor = monitor(installer, FakeProbe())
        await monitor.setup.install()

        await monitor.check()

        #expect(monitor.health == .requiresApproval)
    }

    @Test func givesAServiceJustApprovedTimeToStart() async {
        let installer = FakeInstaller(status: .notRegistered)
        installer.statusAfterRegister = .requiresApproval
        let monitor = monitor(installer, FakeProbe())
        await monitor.setup.install()
        await monitor.check()

        installer.set(.enabled)
        monitor.setup.refresh()
        await monitor.check()

        #expect(monitor.health == .installing)
    }

    @Test func isUnreachableWhenMacOSRefusedTheService() async {
        let installer = FakeInstaller(status: .notFound)
        installer.statusAfterRegister = .notFound
        installer.registerError = FakeError()
        let monitor = monitor(installer, FakeProbe())
        await monitor.setup.install()

        await monitor.check()

        #expect(monitor.health == .unreachable)
    }

    @Test func installsWhileNothingIsRegistered() async {
        let monitor = monitor(FakeInstaller(status: .notRegistered), FakeProbe())

        await monitor.check()

        #expect(monitor.health == .installing)
    }

    @Test(.timeLimit(.minutes(1)))
    func installsThenChecksUntilCancelled() async {
        let probe = FakeProbe()
        probe.answer(mac)
        let installer = FakeInstaller(status: .notRegistered)
        let monitor = monitor(installer, probe)

        let task = Task { await monitor.run(polling: ServicePolling(fast: .milliseconds(10))) }
        while monitor.health != .running(mac) { await Task.yield() }
        task.cancel()
        await task.value

        #expect(installer.calls == [.register])
    }
}
