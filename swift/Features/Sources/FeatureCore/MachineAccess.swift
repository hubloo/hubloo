import Foundation
import Kit

/// MachineAccess pairs the key of the person with machines and changes it on them: the clients of Kit
/// in the app, fakes in the tests.
public struct MachineAccess: Sendable {
    /// Pair pairs the key of the person with the machine of a code, which serves once, and returns
    /// the person, the machine, and the machine as the settings keep it, with the id of the person on
    /// it. A code that names nobody names a new person after the display name, the first name of the
    /// profile.
    public typealias Pair =
        @Sendable (_ code: Hubloo_V1_PairingCode, _ displayName: String) async throws -> PairedMachine
    /// ChangeKey changes the key of the person on the machines of the settings reached through the
    /// network, or goes on with the change under way.
    public typealias ChangeKey = @Sendable (AppSettings) async throws -> KeyChange
    /// IsChangingKey tells whether a change of key has not reached every machine yet.
    public typealias IsChangingKey = @Sendable () async -> Bool

    /// pair pairs with the machine of a code.
    public let pair: Pair
    /// changeKey changes the key on the machines of the settings.
    public let changeKey: ChangeKey
    /// isChangingKey tells a change of key under way.
    public let isChangingKey: IsChangingKey

    /// MachineAccess pairs with pair and changes the key with changeKey.
    public init(pair: @escaping Pair, changeKey: @escaping ChangeKey, isChangingKey: @escaping IsChangingKey) {
        self.pair = pair
        self.changeKey = changeKey
        self.isChangingKey = isChangingKey
    }

    /// MachineAccess pairs and changes the key of the person kept in keys, made the first time a
    /// machine is added; deviceName names this device in the logs of the services.
    public init(keys: any UserKey, deviceName: @escaping @Sendable () -> String) {
        self.init(
            pair: { code, displayName in
                try await PairingClient(keys: keys, deviceName: deviceName()).pair(code, displayName: displayName)
            },
            changeKey: { settings in try await KeyChangeClient(keys: keys).run(on: settings) },
            isChangingKey: { (try? await keys.previousKey()) != nil })
    }
}
