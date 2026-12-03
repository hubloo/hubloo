import Kit
import SwiftUI

/// PinnedKeys tells the key id of the signing key each machine must hold for the app to seal the
/// secrets of a session for it (docs/remote.md, Sealed secrets): the one pinned at pairing for a
/// machine of the network, the one this device read first for the service of this Mac. The
/// connections of the machines know them; a screen reads them from its environment.
public protocol PinnedKeys: Sendable {
    /// pinnedKeyID is the key id the machine machineID must hold, nil while none is known.
    @MainActor func pinnedKeyID(of machineID: String) -> String?
}

/// NoPinnedKeys knows no key: what a screen reads when the app gives it none, which seals for no
/// machine, and lets secrets go in clear only to a service without keys over the socket.
public struct NoPinnedKeys: PinnedKeys {
    public init() {}

    public func pinnedKeyID(of machineID: String) -> String? { nil }
}

/// The connections of the machines know the key of each: the one pinned at pairing for a machine of
/// the network, the one first read for the service of this Mac.
extension MachineConnections: PinnedKeys {}

extension EnvironmentValues {
    /// pinnedKeys are the keys the machines must hold, which the app gives its windows.
    @Entry public var pinnedKeys: any PinnedKeys = NoPinnedKeys()
}
