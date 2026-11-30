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

    /// next is the machine to offer the import options for, once per machine: the first connected
    /// one, by name, that the settings lack or hold without having offered them. None is offered
    /// before the user is onboarded, nor for a service that does not speak the API of the app.
    public static func next(
        settings: AppSettings, info: [String: Hubloo_V1_Machine], isLive: (String) -> Bool
    ) -> OfferedMachine? {
        guard settings.profile.onboarded else { return nil }
        let offered = Set(settings.machines.filter(\.importOffered).map(\.id))
        return info.values
            .filter { !offered.contains($0.id) && isLive($0.id) && MachineCompatibility.isCompatible($0) }
            .sorted { $0.name != $1.name ? $0.name < $1.name : $0.id < $1.id }
            .first
            .map { OfferedMachine(id: $0.id, name: $0.name) }
    }
}

/// ImportOfferModel holds the two import options offered when a machine is added, until the user
/// goes on. The import blocks nothing: the user may always go on without it, its options staying in
/// Réglages › Machines.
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
