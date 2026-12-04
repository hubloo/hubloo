import FeatureCore
import Foundation
import Kit
import Synchronization
import Testing

@testable import SettingsScreen

/// Pairings records the codes a fake MachineAccess pairs with, the display names it sends, and the
/// lists it changes the key on.
final class Pairings: Sendable {
    struct State {
        var codes: [Hubloo_V1_PairingCode] = []
        var displayNames: [String] = []
        var changes: [AppSettings] = []
    }

    let state = Mutex(State())
    var codes: [Hubloo_V1_PairingCode] { state.withLock { $0.codes } }
    var displayNames: [String] { state.withLock { $0.displayNames } }
    var changes: [AppSettings] { state.withLock { $0.changes } }

    /// access pairs with what pair returns or throws, and changes the key as changeKey does.
    func access(
        pair: @escaping @Sendable (Hubloo_V1_PairingCode) throws -> PairedMachine,
        changeKey: @escaping @Sendable () throws -> KeyChange = { .done }, isChangingKey: Bool = false
    ) -> MachineAccess {
        MachineAccess(
            pair: { [self] code, displayName in
                state.withLock {
                    $0.codes.append(code)
                    $0.displayNames.append(displayName)
                }
                return try pair(code)
            },
            changeKey: { [self] settings in
                state.withLock { $0.changes.append(settings) }
                return try changeKey()
            },
            isChangingKey: { isChangingKey })
    }
}

/// A pairing code of the machine at address, as `hubloo pair` prints it.
func pairingCode(address: String = "https://100.96.140.41:7443") -> Hubloo_V1_PairingCode {
    .with {
        $0.address = address
        $0.mode = .mtls
        $0.serverKeyID = "server-key"
        $0.codeID = "code-1"
        $0.secret = Data(repeating: 7, count: 32)
    }
}

/// The entry PairingClient gives for the machine of a code, the person usr_7 on it.
func entry(_ code: Hubloo_V1_PairingCode, id: String = "mch_turing", name: String = "Turing") -> MachineEntry {
    MachineEntry(
        id: id, name: name,
        transport: .network(
            NetworkMachine(address: code.address, mode: .mtls, serverKeyID: code.serverKeyID, userID: "usr_7")))
}

/// What PairingClient answers for the machine of a code, the person usr_7 on it.
func paired(_ code: Hubloo_V1_PairingCode) -> PairedMachine {
    let entry = entry(code)
    return PairedMachine(
        user: .with {
            $0.id = "usr_7"
            $0.name = "maxime"
        },
        machine: .with {
            $0.id = entry.id
            $0.name = entry.name
        }, entry: entry)
}
