import Foundation
import Synchronization
import Testing

@testable import ServiceSetup

/// A clock of ticks: each pause of the monitor is one tick, and the monitor stops at the last one.
final class TickSleeper: Sendable {
    private let ticks = Mutex(0)
    private let last: Int
    private let onTick: @Sendable (Int) -> Void

    /// A sleeper that stops the monitor at its tick number last, calling onTick with each tick
    /// before.
    init(last: Int, onTick: @escaping @Sendable (Int) -> Void = { _ in }) {
        self.last = last
        self.onTick = onTick
    }

    var count: Int { ticks.withLock { $0 } }

    @Sendable func sleep(_ duration: Duration) async throws {
        let tick = ticks.withLock {
            $0 += 1
            return $0
        }
        if tick >= last { throw CancellationError() }
        onTick(tick)
    }
}

/// Counts the probes a service receives, answering with a machine or with silence.
final class CountingProbe: Sendable {
    private let state = Mutex<(count: Int, answer: MachineIdentity?)>((0, nil))

    init(_ answer: MachineIdentity?) {
        state.withLock { $0.answer = answer }
    }

    var count: Int { state.withLock { $0.count } }

    func callAsFunction() -> MachineIdentity? {
        state.withLock {
            $0.count += 1
            return $0.answer
        }
    }
}

@MainActor
struct ServicePollingTests {
    let mac = MachineIdentity(name: "Mac de Maxime", version: "abc1234")
    let polling = ServicePolling()
    let live = ServiceSignals(streamLive: true, active: true)

    @Test func pollsFastWhileTheServiceIsDownOrStarting() {
        for health in [ServiceHealth.installing, .requiresApproval, .unreachable] {
            #expect(polling.interval(health: health, missed: false, signals: live) == .seconds(2))
        }
    }

    @Test func pollsFastOnceARunningServiceMissedAProbe() {
        #expect(polling.interval(health: .running(mac), missed: true, signals: live) == .seconds(2))
    }

    @Test func pollsRarelyWhileTheStreamIsLive() {
        #expect(polling.interval(health: .running(mac), missed: false, signals: live) == .seconds(30))
    }

    @Test func pollsMoreOftenWhileTheStreamIsNotLive() {
        let signals = ServiceSignals(streamLive: false, active: true)

        #expect(polling.interval(health: .running(mac), missed: false, signals: signals) == .seconds(10))
    }

    @Test func backsOffInTheBackground() {
        for streamLive in [true, false] {
            let signals = ServiceSignals(streamLive: streamLive, active: false)
            #expect(polling.interval(health: .running(mac), missed: false, signals: signals) == .seconds(120))
        }
    }

    private func monitor(_ probe: CountingProbe, _ sleeper: TickSleeper) -> ServiceMonitor {
        let setup = ServiceSetup(installer: FakeInstaller(status: .notRegistered), record: FakeRecord(), build: "1.0")
        return ServiceMonitor(setup: setup, sleep: sleeper.sleep) { probe() }
    }

    @Test func probesALiveServiceEveryThirtySeconds() async {
        let probe = CountingProbe(mac)
        let sleeper = TickSleeper(last: 31)
        let monitor = monitor(probe, sleeper)
        monitor.signals = { [live] in live }

        await monitor.run()

        // Every tick is 2 s: a probe at the start, then after the 15th and the 30th tick.
        #expect(probe.count == 3)
    }

    @Test func probesASilentServiceEveryTick() async {
        let probe = CountingProbe(nil)
        let sleeper = TickSleeper(last: 11)
        let monitor = monitor(probe, sleeper)
        monitor.signals = { [live] in live }

        await monitor.run()

        #expect(probe.count == 11)
    }

    @Test func probesAtOnceWhenTheStreamBreaks() async {
        let probe = CountingProbe(mac)
        let streamLive = Mutex(true)
        let sleeper = TickSleeper(last: 6) { tick in
            if tick == 3 { streamLive.withLock { $0 = false } }
        }
        let monitor = monitor(probe, sleeper)
        monitor.signals = { ServiceSignals(streamLive: streamLive.withLock { $0 }, active: true) }

        await monitor.run()

        // A probe at the start, then one right after the tick that saw the stream break.
        #expect(probe.count == 2)
        #expect(sleeper.count == 6)
    }
}
