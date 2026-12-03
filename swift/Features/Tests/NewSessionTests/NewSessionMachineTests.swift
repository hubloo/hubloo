import FeatureCore
import Foundation
import Kit
import Testing

@testable import NewSession

/// The machine a new session stands on as the machines connect, and as the person picks one.
@MainActor @Suite struct NewSessionMachineTests {
    private let sessions: [Hubloo_V1_Session] = [("a", "turing", 1.0), ("b", "mac", 5.0)].map { id, machine, ago in
        var session = PreviewFixtures.session(id, "Title", cwd: "/src", state: .done, createdMinutesAgo: ago)
        session.machineID = machine
        return session
    }

    private func machines(mac: Bool, turing: Bool) -> [MachineChoice] {
        [
            MachineChoice(id: "mac", name: "Mac", isConnected: mac, isLocal: true),
            MachineChoice(id: "turing", name: "Turing", isConnected: turing),
        ]
    }

    @Test func movesFromAMachineOfflineToOneConnectedUntilOneIsPicked() {
        let model = NewSessionModel()

        model.follow(machines(mac: false, turing: false), sessions: sessions, beside: nil)
        #expect(model.machineID == "turing", "nothing connected yet: the machine of the latest session")
        #expect(!model.isMachineConnected)
        #expect(!model.isMachinePicked)

        model.follow(machines(mac: true, turing: false), sessions: sessions, beside: nil)
        #expect(model.machineID == "mac", "this Mac connected first: Send is not left disabled")
        #expect(model.isMachineConnected)

        model.follow(machines(mac: true, turing: true), sessions: sessions, beside: nil)
        #expect(model.machineID == "mac", "a machine connected stays chosen")

        model.pick(machine: "turing")
        model.follow(machines(mac: true, turing: false), sessions: sessions, beside: nil)
        #expect(model.machineID == "turing", "a machine picked stays, offline")
        #expect(!model.isMachineConnected)
        #expect(model.isMachinePicked)
    }

    @Test func startsBesideOnTheMachineOfItsChat() {
        let model = NewSessionModel()

        model.follow(machines(mac: true, turing: false), sessions: sessions, beside: "turing")

        #expect(model.machineID == "turing")
        #expect(model.isMachinePicked, "⌘D chose the machine")
        #expect(!model.canSend, "offline: nothing starts")
    }

    @Test func remembersAMachineThePersonPicked() {
        let model = NewSessionModel()
        model.machineID = "turing"
        #expect(!model.isMachinePicked, "a machine the new session chose itself")
        model.pick(machine: "mac")
        #expect(model.machineID == "mac")
        #expect(model.isMachinePicked)
        model.reset()
        #expect(model.isMachinePicked, "the next new session keeps the machine picked")
    }
}
