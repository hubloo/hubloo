import Foundation
import Kit
import Testing

@testable import FeatureCore

/// This Mac as this device knows it, before its service answers too.
@MainActor @Suite struct LocalMachineTests {
    @Test func knowsThisMacByTheIdThisDeviceSavedBeforeItsServiceAnswers() async throws {
        let suite = "MachineSymbolTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Store()
        let settings = PreviewFixtures.settingsModel()
        #expect(MachineConnections(store: store, settings: settings, defaults: defaults).knownLocalMachineID == nil)

        defaults.set("mbp", forKey: MachineConnections.localMachineKey)
        let connections = MachineConnections(store: store, settings: settings, defaults: defaults)
        #expect(connections.localMachineID == nil)
        #expect(connections.knownLocalMachineID == "mbp", "the id its service gave last, on this device")

        let machines = FakeMachines()
        machines.serve("mini")
        await connections.connectLocal(through: machines.link("mini"))
        #expect(connections.knownLocalMachineID == "mini", "the id its service gives now")
        await store.disconnect(machine: "mini")
    }
}
