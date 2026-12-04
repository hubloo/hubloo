import FeatureCore
import Onboarding
import ServiceSetup

/// ScratchImportOffer answers the import offer a scratch instance shows for the machine of its run,
/// whose settings start empty: the harness gets the window of a user who answered Later without
/// pressing the button, which a terminal without Accessibility cannot do.
@MainActor
enum ScratchImportOffer {
    /// Answers Later for the machine services follow in instance, as the button does, once the
    /// machine answered.
    static func later(of services: AppServices, in instance: ScratchInstance) async throws -> String {
        for _ in 0..<100 where services.machines.localMachineID == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let id = services.machines.localMachineID, let machine = services.store.machineInfo[id] else {
            throw ScratchError("the machine of the run did not answer")
        }
        ImportOfferModel().later(
            for: OfferedMachine(id: id, name: machine.name), socketPath: instance.socketPath,
            settings: services.settings)
        return ""
    }
}
