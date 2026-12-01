import Foundation
import Synchronization

/// UpdateInbox holds what the connections of the machines handed over and the store has not applied
/// yet, in the order they handed it over. The connections post from their own actors; the main
/// actor takes everything at once, about once per frame of the display, rather than one job per
/// event: twenty agents at work send hundreds of events a second.
final class UpdateInbox: Sendable {
    /// Posted is an update of a machine, from the connection token gave it.
    struct Posted: Sendable {
        let update: SyncUpdate
        let machineID: String
        let token: Int
    }

    private struct State {
        var posted: [Posted] = []
        var isScheduled = false
    }

    private let state = Mutex(State())

    /// Appends update; returns true when the inbox was empty and waits for a drain to be scheduled.
    func post(_ update: SyncUpdate, from machineID: String, token: Int) -> Bool {
        state.withLock { state in
            state.posted.append(Posted(update: update, machineID: machineID, token: token))
            defer { state.isScheduled = true }
            return !state.isScheduled
        }
    }

    /// Takes everything posted, in order; the next post schedules a drain again.
    func take() -> [Posted] {
        state.withLock { state in
            state.isScheduled = false
            defer { state.posted = [] }
            return state.posted
        }
    }

    /// Whether anything waits to be applied.
    var isEmpty: Bool { state.withLock { $0.posted.isEmpty } }
}

/// The updates of the connections, applied in batches.
extension Store {
    /// The handler a connection of the machine machineID hands its updates to: it posts them to the
    /// inbox, and schedules a drain on the main actor for the first one of a batch.
    func handler(for machineID: String, token: Int) -> @Sendable (SyncUpdate) async -> Void {
        let inbox = inbox
        return { [weak self] update in
            guard inbox.post(update, from: machineID, token: token) else { return }
            Task { @MainActor [weak self] in await self?.drainSoon() }
        }
    }

    /// Waits for the next frame of the display, counted from the last drain, then applies the batch.
    /// A drain long after the last one runs at once, so a lone event is not held back.
    private func drainSoon() async {
        if let lastDrain, lastDrain + batchInterval > .now {
            try? await Task.sleep(until: lastDrain + batchInterval, clock: .continuous)
        }
        drainInbox()
    }

    /// Applies everything the connections handed over, in order, in one pass, then shows the live
    /// text it brought. An update of a connection no longer that of its machine is dropped.
    func drainInbox() {
        let batch = inbox.take()
        guard !batch.isEmpty else { return }
        lastDrain = .now
        let signpost = StoreSignposts.signposter.beginInterval("ApplyBatch", "\(batch.count) updates")
        defer { StoreSignposts.signposter.endInterval("ApplyBatch", signpost) }
        var bringsLiveText = false
        for posted in batch where machines[posted.machineID]?.token == posted.token {
            if case .live = posted.update { bringsLiveText = true }
            apply(posted.update, from: posted.machineID)
        }
        if bringsLiveText { flushLiveNow() }
    }
}
