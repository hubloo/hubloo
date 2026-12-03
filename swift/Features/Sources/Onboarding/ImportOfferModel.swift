import FeatureCore
import Foundation
import Kit
import Observation

/// OfferedMachine is a machine whose import options are offered.
public struct OfferedMachine: Identifiable, Equatable, Sendable {
    /// id is the identifier the machine gives itself.
    public let id: String
    /// name is the name of the machine.
    public let name: String

    /// OfferedMachine names the machine id.
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// next is the machine to offer the import options for, once: this Mac, localMachineID, once
    /// connected, when the settings lack it or hold it without having offered them. The history of the
    /// terminal is imported on the Mac of the app alone, never on a machine reached through the
    /// network (docs/remote.md). Nothing is offered before the user is onboarded, nor for a service
    /// that does not speak the API of the app.
    public static func next(
        settings: AppSettings, info: [String: Hubloo_V1_Machine], localMachineID: String?, isLive: (String) -> Bool
    ) -> OfferedMachine? {
        guard settings.profile.onboarded, let localMachineID, let machine = info[localMachineID] else { return nil }
        let offered = settings.machines.contains { $0.id == localMachineID && $0.importOffered }
        guard !offered, isLive(localMachineID), MachineCompatibility.isCompatible(machine) else { return nil }
        return OfferedMachine(id: machine.id, name: machine.name)
    }
}

/// ImportOfferModel holds the two import options offered when a machine is added, until the user
/// goes on. The import blocks nothing: the user may always go on without it, its options staying in
/// Settings › Machines.
@MainActor @Observable
public final class ImportOfferModel {
    /// importExisting asks for the conversations already on the machine.
    public var importExisting = true
    /// autoImport asks for the new conversations held outside the app, as they are written.
    public var autoImport = true
    /// isSending tells the choice is on its way to the service.
    public private(set) var isSending = false
    /// failed tells the service did not take the choice; going on again sends it again, and later
    /// goes on without it.
    public private(set) var failed = false

    /// ImportOfferModel starts with both options on.
    public init() {}

    /// accept sends the choice to the service of machine, which keeps it for the user and starts
    /// the import asked for, then records in settings that the options were offered. It returns
    /// whether it went through.
    @discardableResult
    public func accept(
        for machine: OfferedMachine, socketPath: String, in store: Store, settings: SettingsModel
    ) async -> Bool {
        guard !isSending else { return false }
        isSending = true
        defer { isSending = false }
        do {
            try await store.updateImport(of: machine.id, importExisting: importExisting, autoImport: autoImport)
            try Self.recordOffer(of: machine, socketPath: socketPath, in: settings)
            failed = false
            return true
        } catch {
            failed = true
            return false
        }
    }

    /// later goes on without sending anything: the service keeps its options as they are, which the
    /// settings change afterwards.
    public func later(for machine: OfferedMachine, socketPath: String, settings: SettingsModel) {
        guard !isSending else { return }
        do {
            try Self.recordOffer(of: machine, socketPath: socketPath, in: settings)
        } catch {
            failed = true
        }
    }

    /// recordOffer records in settings that the options of machine were offered, adding the machine,
    /// reached through socketPath, when the settings lack it.
    private static func recordOffer(of machine: OfferedMachine, socketPath: String, in settings: SettingsModel) throws {
        try settings.update { settings in
            if let index = settings.machines.firstIndex(where: { $0.id == machine.id }) {
                settings.machines[index].importOffered = true
            } else {
                settings.machines.append(
                    MachineEntry(
                        id: machine.id, name: machine.name, transport: .localSocket(path: socketPath),
                        importOffered: true))
            }
        }
    }
}
