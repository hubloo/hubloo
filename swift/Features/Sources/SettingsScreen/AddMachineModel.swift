import FeatureCore
import Foundation
import Kit
import Network
import Observation

/// AddMachineFailure is why a machine could not be added, in words for the user, after the status
/// the service answered (docs/remote.md, the errors of POST /v1/pair).
public enum AddMachineFailure: Equatable, Sendable {
    /// invalidCode: the text pasted is not a pairing code this app reads.
    case invalidCode
    /// codeRefused: the machine refused the code, used, expired, cancelled, burnt or mistyped (401).
    case codeRefused
    /// keyRefused: the machine refused the key of the person (400).
    case keyRefused
    /// keyTaken: another person holds the key on the machine, or it was revoked there (409).
    case keyTaken
    /// tooManyAttempts: the machine limits the pairings of a client (429).
    case tooManyAttempts
    /// unproven: the machine did not prove the key the code pins; nothing was kept of it.
    case unproven
    /// unreachable: nothing answered at the address of the code.
    case unreachable(address: String)
    /// keychain: the key of the person could not be read or kept.
    case keychain
    /// keyNotKept: no keychain of this Mac takes the key of the person, which would be gone at the next
    /// launch; nothing reached the machine.
    case keyNotKept
    /// other: anything else the machine answered.
    case other

    /// AddMachineFailure reads error, thrown pairing with the machine at address.
    public init(_ error: any Error, address: String) {
        switch error {
        case let error as APIError: self = Self(status: error.status)
        case let error as RemoteMachineError: self = Self(error)
        case is SecretStoreError: self = .keychain
        case is TimeoutError, is NWError, is HTTPError, is WebSocketError, is URLError, is POSIXError:
            self = .unreachable(address: address)
        default: self = .other
        }
    }

    /// AddMachineFailure reads the status the machine answered.
    init(status: Int) {
        switch status {
        case 401: self = .codeRefused
        case 400: self = .keyRefused
        case 409: self = .keyTaken
        case 429: self = .tooManyAttempts
        default: self = .other
        }
    }

    /// AddMachineFailure reads what went wrong reaching the machine through its network listener.
    init(_ error: RemoteMachineError) {
        switch error {
        case .invalidPairingCode, .invalidAddress: self = .invalidCode
        case .serverKeyMismatch, .serverProofMismatch, .invalidServerKeys: self = .unproven
        case .invalidKey, .noPersonKey: self = .keychain
        case .keyNotKept: self = .keyNotKept
        case .keyRefused: self = .keyRefused
        }
    }

    /// message says what went wrong and what to do about it, in Markdown: a command between
    /// backquotes.
    public var message: String {
        switch self {
        case .invalidCode:
            String(
                localized: "This isn’t a pairing code. Copy the whole code `hubloo pair` shows, from `hubloo1:`",
                bundle: #bundle)
        case .codeRefused:
            String(
                localized:
                    "The machine refused this code: it was used, it expired, or it was mistyped. Run `hubloo pair` again for a new one.",
                bundle: #bundle)
        case .keyRefused: String(localized: "The machine refused your key.", bundle: #bundle)
        case .keyTaken:
            String(localized: "On this machine, your key belongs to someone else or was revoked.", bundle: #bundle)
        case .tooManyAttempts: String(localized: "Too many attempts. Wait a minute, then try again.", bundle: #bundle)
        case .unproven:
            String(localized: "The machine didn’t prove it’s the one of this code. Nothing was added.", bundle: #bundle)
        case .unreachable(let address):
            String(
                localized: "Can’t reach \(address). Check that the machine is on and its port open.", bundle: #bundle)
        case .keychain: String(localized: "Your key couldn’t be read or saved in the keychain.", bundle: #bundle)
        case .keyNotKept:
            String(
                localized: "Your key can’t be kept: no keychain of this Mac takes it. The code wasn’t used.",
                bundle: #bundle)
        case .other: String(localized: "The machine couldn’t be added.", bundle: #bundle)
        }
    }
}

/// AddMachineModel adds a machine from the code `hubloo pair` printed on it: it pairs the key of the
/// person with the machine, then adds the machine to the settings, which iCloud brings to the other
/// devices, and which the connections of the app follow, connecting it.
@MainActor @Observable
public final class AddMachineModel {
    /// code is the text pasted.
    public var code = ""
    /// isPairing tells the pairing is under way.
    public private(set) var isPairing = false
    /// failure is why the last attempt failed, until the next one.
    public private(set) var failure: AddMachineFailure?

    /// AddMachineModel starts with nothing pasted.
    public init() {}

    /// canAdd tells whether a code is pasted and no pairing runs.
    public var canAdd: Bool {
        !isPairing && !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// add pairs with the machine of the code through access, then adds it to settings; it returns
    /// whether the machine was added. The first name of the profile names the person on a machine
    /// whose code names nobody. A code that does not read as one is refused before anything reaches
    /// the network.
    @discardableResult
    public func add(with access: MachineAccess, to settings: SettingsModel) async -> Bool {
        guard canAdd else { return false }
        let pairing: Hubloo_V1_PairingCode
        do {
            pairing = try Hubloo_V1_PairingCode(text: code)
        } catch {
            failure = .invalidCode
            return false
        }
        isPairing = true
        failure = nil
        defer { isPairing = false }
        do {
            let paired = try await access.pair(pairing, settings.settings.profile.firstName)
            try settings.update { Self.add(paired.entry, to: &$0.machines) }
            return true
        } catch {
            failure = AddMachineFailure(error, address: pairing.address)
            return false
        }
    }

    /// add puts entry in machines: in the place of the machine it pairs again, keeping whether its
    /// import options were offered, or at the end.
    static func add(_ entry: MachineEntry, to machines: inout [MachineEntry]) {
        guard let index = machines.firstIndex(where: { $0.id == entry.id }) else {
            machines.append(entry)
            return
        }
        var paired = entry
        paired.importOffered = machines[index].importOffered
        machines[index] = paired
    }
}
