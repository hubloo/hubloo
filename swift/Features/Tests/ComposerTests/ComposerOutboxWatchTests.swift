import FeatureCore
import Foundation
import Synchronization
import Testing

@testable import Composer
@testable import Kit

/// DelayRecorder records the waits of an outbox between its retries, and waits none.
private final class DelayRecorder: Sendable {
    private let delays = Mutex<[Duration]>([])

    var recorded: [Duration] { delays.withLock { $0 } }

    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] delay in
            self.delays.withLock { $0.append(delay) }
            await Task.yield()
        }
    }
}

/// suspendedUntilCancelled is a wait between retries that never ends unless its task is cancelled.
private let suspendedUntilCancelled: @Sendable (Duration) async throws -> Void = { _ in
    let (stream, continuation) = AsyncStream.makeStream(of: Never.self)
    for await _ in stream {}
    continuation.finish()
    try Task.checkCancellation()
}

/// The outbox as the app runs it: following the session in the Store, and retrying a refused flush.
@MainActor
@Suite struct ComposerOutboxWatchTests {
    private func turnEnds(in store: Store, seq: Int64 = 1) {
        store.apply(
            .event(
                .with {
                    $0.seq = seq
                    $0.session = Sessions.session(state: .waiting)
                }), from: PreviewFixtures.machineID)
    }

    @Test func theQueueLeavesOnceTheStoreSaysTheTurnEnded() async {
        let store = Sessions.store(Sessions.session(state: .working))
        let outbox = ComposerOutbox()
        let commands = RecordingCommands()
        outbox.enqueue("un", in: Sessions.id)
        outbox.enqueue("deux", in: Sessions.id)

        outbox.watch(Sessions.id, in: store, through: commands)
        outbox.watch(Sessions.id, in: store, through: commands)
        for _ in 0..<50 { await Task.yield() }
        #expect(commands.commands.isEmpty, "the agent still works")

        turnEnds(in: store)
        for _ in 0..<1_000 where !outbox.messages(in: Sessions.id).isEmpty { await Task.yield() }

        #expect(commands.commands == [.send("un", now: false), .send("deux", now: false)])
    }

    @Test func aWatchEndsOnceNothingWaitsAndAnotherCanFollow() async {
        let store = Sessions.store(Sessions.session(state: .working))
        let outbox = ComposerOutbox()
        let first = RecordingCommands()
        outbox.enqueue("un", in: Sessions.id)
        outbox.watch(Sessions.id, in: store, through: first)
        turnEnds(in: store)
        for _ in 0..<1_000 where outbox.isWatching(Sessions.id) { await Task.yield() }
        #expect(!outbox.isWatching(Sessions.id), "nothing waits any more")

        store.apply(
            .event(
                .with {
                    $0.seq = 2
                    $0.session = Sessions.session(state: .working)
                }), from: PreviewFixtures.machineID)
        let second = RecordingCommands()
        outbox.enqueue("deux", in: Sessions.id)
        outbox.watch(Sessions.id, in: store, through: second)
        turnEnds(in: store, seq: 3)
        for _ in 0..<1_000 where !outbox.messages(in: Sessions.id).isEmpty { await Task.yield() }

        #expect(first.commands == [.send("un", now: false)])
        #expect(second.commands == [.send("deux", now: false)], "the second watch sends through its own commands")
    }

    @Test func theWaitBetweenRetriesDoublesUpToItsLast() async {
        let delays = DelayRecorder()
        let outbox = ComposerOutbox(sleep: delays.sleep)
        let commands = RecordingCommands()
        commands.refusals = ["un": 7]
        outbox.enqueue("un", in: "s")

        await outbox.flush("s", through: commands) { .waiting }
        for _ in 0..<5_000 where outbox.isRetrying("s") { await Task.yield() }

        #expect(!outbox.isRetrying("s"))
        #expect(delays.recorded == [1, 2, 4, 8, 16, 30, 30].map { Duration.seconds($0) })
        #expect(commands.commands == [.send("un", now: false)])
    }

    @Test func aMessageQueuedWhileTheFlushIsRefusedFollowsTheOthers() async {
        let outbox = ComposerOutbox(sleep: suspendedUntilCancelled)
        let commands = RecordingCommands()
        commands.refused = ["deux"]
        outbox.enqueue("un", in: "s")
        outbox.enqueue("deux", in: "s")
        var queued = false
        commands.whileSending = {
            guard !queued else { return }
            queued = true
            outbox.enqueue("trois", in: "s")
        }

        await outbox.flush("s", through: commands) { .waiting }

        #expect(commands.commands == [.send("un", now: false)])
        #expect(outbox.messages(in: "s").map(\.text) == ["deux", "trois"])
    }

    @Test func aMessageRefusedForGoodKeepsItsPlaceBeforeOnesQueuedDuringTheFlush() async {
        let outbox = ComposerOutbox()
        let commands = RecordingCommands()
        commands.rejected = ["un"]
        outbox.enqueue("un", in: "s")
        var queued = false
        commands.whileSending = {
            guard !queued else { return }
            queued = true
            outbox.enqueue("deux", in: "s")
        }

        await outbox.flush("s", through: commands) { .waiting }

        #expect(outbox.messages(in: "s").map(\.text) == ["un", "deux"])
        #expect(outbox.messages(in: "s").map(\.isRefused) == [true, false])
    }

    // A retry that never ends fails the test rather than hanging the run.
    @Test(.timeLimit(.minutes(1))) func retriesOnTheSystemClock() async throws {
        let outbox = ComposerOutbox()
        let commands = RecordingCommands()
        commands.refusals = ["un": 1]
        outbox.enqueue("un", in: "s")

        await outbox.flush("s", through: commands) { .waiting }
        #expect(outbox.isRetrying("s"))
        // The retry runs on the main actor, which the other suites keep busy: the test waits for it
        // to end, however late, rather than for a time.
        await outbox.retryEnded("s")

        #expect(!outbox.isRetrying("s"))
        #expect(outbox.messages(in: "s").isEmpty)
    }
}
