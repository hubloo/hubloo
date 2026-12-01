import Foundation
import Observation
import Testing

@testable import Kit

/// A session of the index tests, on machine.
private func indexed(
    _ id: String, machine: String, updated: Int64, archived: Bool = false, imported: Bool = false,
    parent: String = ""
) -> Hubloo_V1_Session {
    .with {
        $0.id = id
        $0.machineID = machine
        $0.updateTime = .with { $0.seconds = updated }
        $0.archived = archived
        $0.imported = imported
        $0.parentSessionID = parent
    }
}

/// The sessions in the order of the lists, sorted from scratch.
private func listed(_ sessions: [Hubloo_V1_Session]) -> [String] {
    sessions.filter { !$0.archived }
        .sorted { ($0.updateTime.seconds, $1.id) > ($1.updateTime.seconds, $0.id) }
        .map(\.id)
}

/// The session that answers for machine, found by walking them all.
private func answering(_ sessions: [Hubloo_V1_Session], on machine: String?) -> String? {
    sessions
        .filter { $0.parentSessionID.isEmpty && (machine == nil || $0.machineID == machine) }
        .sorted { lhs, rhs in
            let lhsRank = (lhs.archived || lhs.imported) ? 0 : 1
            let rhsRank = (rhs.archived || rhs.imported) ? 0 : 1
            if lhsRank != rhsRank { return lhsRank > rhsRank }
            if lhs.updateTime.seconds != rhs.updateTime.seconds {
                return lhs.updateTime.seconds > rhs.updateTime.seconds
            }
            return lhs.id < rhs.id
        }
        .first?.id
}

@MainActor @Suite struct StoreSessionIndexTests {
    @Test func listsTheSessionsNotArchivedTheLatestFirst() {
        let store = Store(
            snapshot: StoreSnapshot(machines: [
                "m1": .init(sessions: [
                    indexed("a", machine: "m1", updated: 1), indexed("b", machine: "m1", updated: 3),
                    indexed("c", machine: "m1", updated: 2, archived: true),
                ]),
                "m2": .init(sessions: [indexed("d", machine: "m2", updated: 2)]),
            ]))
        #expect(store.sessions().map(\.id) == ["b", "d", "a"])

        store.apply(sessionEvent(1, indexed("a", machine: "m1", updated: 4)), from: "m1")
        store.apply(sessionEvent(2, indexed("c", machine: "m1", updated: 5)), from: "m1")
        store.apply(sessionEvent(3, indexed("b", machine: "m1", updated: 3, archived: true)), from: "m1")

        #expect(store.sessions().map(\.id) == ["c", "a", "d"])
        #expect(Set(store.unorderedSessions().map(\.id)) == ["a", "b", "c", "d"])
        #expect(store.sessions(includeArchived: true).map(\.id) == ["c", "a", "b", "d"])
    }

    @Test func answersForAMachineWithItsLatestSessionNotArchived() {
        let store = Store()
        store.apply(sessionEvent(1, indexed("old", machine: "m1", updated: 1)), from: "m1")
        store.apply(sessionEvent(2, indexed("new", machine: "m1", updated: 5)), from: "m1")
        store.apply(sessionEvent(3, indexed("imported", machine: "m1", updated: 9, imported: true)), from: "m1")
        store.apply(sessionEvent(4, indexed("sub", machine: "m1", updated: 9, parent: "new")), from: "m1")
        store.apply(sessionEvent(1, indexed("box", machine: "m2", updated: 7)), from: "m2")

        #expect(store.latestSessionID(on: "m1") == "new")
        #expect(store.latestSessionID(on: "m2") == "box")
        #expect(store.latestSessionID(on: nil) == "box")

        store.apply(sessionEvent(5, indexed("new", machine: "m1", updated: 5, archived: true)), from: "m1")
        #expect(store.latestSessionID(on: "m1") == "old", "an archived session gives way")
        store.apply(sessionEvent(2, indexed("box", machine: "m2", updated: 7, archived: true)), from: "m2")
        #expect(store.latestSessionID(on: "m2") == "box", "an archived session answers when there is no other")
        #expect(store.latestSessionID(on: nil) == "old")
        #expect(store.latestSessionID(on: "none") == nil)
    }

    @Test func keepsTheOrdersOfEveryChangeAsASortFromScratch() {
        var random = SystemRandomNumberGenerator()
        let store = Store()
        var seq: [String: Int64] = [:]
        for step in 0..<600 {
            let machine = ["m1", "m2", "m3"].randomElement(using: &random) ?? "m1"
            let id = "s\(Int.random(in: 0..<40, using: &random))"
            seq[machine, default: 0] += 1
            let held = store.session(id)
            if held != nil, Int.random(in: 0..<8, using: &random) == 0 {
                var deleted = held ?? Hubloo_V1_Session()
                deleted.deleted = true
                store.apply(sessionEvent(seq[machine] ?? 0, deleted), from: store.machine(of: id) ?? machine)
            } else {
                let session = indexed(
                    id, machine: held?.machineID ?? machine, updated: Int64.random(in: 0..<30, using: &random),
                    archived: Int.random(in: 0..<4, using: &random) == 0,
                    imported: Int.random(in: 0..<5, using: &random) == 0,
                    parent: id.hasSuffix("7") ? "s0" : "")
                store.apply(sessionEvent(seq[machine] ?? 0, session), from: store.machine(of: id) ?? machine)
            }
            let all = store.unorderedSessions()
            #expect(store.sessions().map(\.id) == listed(all), "step \(step)")
            for machine in ["m1", "m2", "m3", nil] {
                #expect(store.latestSessionID(on: machine) == answering(all, on: machine), "step \(step)")
            }
        }
    }

    @Test func aChangeOfAnArchivedSessionLeavesTheListAlone() async {
        let store = Store(
            snapshot: StoreSnapshot(machines: [
                "m1": .init(sessions: [
                    indexed("a", machine: "m1", updated: 1), indexed("b", machine: "m1", updated: 3, archived: true),
                ])
            ]))
        let changed = Changed()
        withObservationTracking {
            _ = store.sessions()
        } onChange: {
            changed.value = true
        }

        store.apply(sessionEvent(1, indexed("b", machine: "m1", updated: 4, archived: true)), from: "m1")

        #expect(!changed.value)
    }
}

/// Changed records that an observation fired.
private final class Changed: @unchecked Sendable {
    var value = false
}
