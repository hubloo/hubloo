import DesignSystem
import Kit
import Testing

@testable import FeatureCore

/// The symbol of a machine, the same in Settings › Machines and in a new session.
@Suite struct MachineSymbolTests {
    @Test func drawsAMachineOfTheNetworkByItsSystemAndTheMacsOfTheUserAsLaptops() {
        func machine(_ system: String) -> Hubloo_V1_Machine { .with { $0.os = system } }
        #expect(Symbol.machine(throughNetwork: true, machine("darwin")) == .macMini)
        #expect(Symbol.machine(throughNetwork: true, machine("linux")) == .server)
        #expect(Symbol.machine(throughNetwork: true, nil) == .remoteMachine, "neutral until it said")
        #expect(Symbol.machine(throughNetwork: true, machine("")) == .remoteMachine)
        #expect(Symbol.machine(throughNetwork: false, machine("darwin")) == .laptop)
        #expect(Symbol.machine(throughNetwork: false, nil) == .laptop)
    }
}
