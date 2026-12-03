import Foundation
import Kit
import Observation

/// KeyChangeModel changes the key of the person on their machines, from the settings, and tells how
/// far the change went. The app holds one, which goes on with a change under way on its own once a
/// machine it did not reach is live again (follow).
@MainActor @Observable
public final class KeyChangeModel {
    /// Phase is where the change stands.
    public enum Phase: Equatable, Sendable {
        /// idle: no change asked here, none known under way.
        case idle
        /// changing: the change runs.
        case changing
        /// done: every machine has the new key, the old one is revoked.
        case done
        /// pending: the machines named, by name, lack the new key; none named for a change left under
        /// way before, or for machines this version cannot read.
        case pending([String])
        /// failed: the change could not start, nor go on, for the reason given.
        case failed(KeyChangeFailure)
    }

    /// phase is where the change stands.
    public private(set) var phase = Phase.idle
    /// The machines the change did not reach, by id; empty when they are not known, as for a change
    /// left under way before.
    @ObservationIgnored private var waitingFor: Set<String> = []
    /// The machines of the network live as the change last started.
    @ObservationIgnored private var triedWith: Set<String> = []
    /// liveNow reads the machines of the network live now, once follow runs.
    @ObservationIgnored var liveNow: (@MainActor () -> Set<String>)?

    /// KeyChangeModel starts idle.
    public init() {}

    /// isUnderWay tells whether a change runs, or did not reach every machine.
    public var isUnderWay: Bool {
        switch phase {
        case .changing, .pending, .failed: true
        case .idle, .done: false
        }
    }

    /// follow tells a change left under way, then goes on with it each time a machine it waits for
    /// comes live, through access, until the task that runs it is cancelled.
    public func follow(_ connections: MachineConnections, access: MachineAccess, settings: SettingsModel) async {
        liveNow = { connections.liveRemoteMachineIDs }
        await load(with: access)
        let lives = Observations { connections.liveRemoteMachineIDs }
        for await live in lives {
            await resume(live: live, with: access, in: settings)
        }
    }

    /// resume goes on with the change under way when a machine it waits for is live and was not as
    /// the change last started, or went away since: any such machine, when they are not known.
    public func resume(live: Set<String>, with access: MachineAccess, in settings: SettingsModel) async {
        guard case .pending = phase else { return }
        // A machine gone since the change started counts as new once it comes back.
        triedWith.formIntersection(live)
        let fresh = live.subtracting(triedWith)
        guard waitingFor.isEmpty ? !fresh.isEmpty : !waitingFor.isDisjoint(with: fresh) else { return }
        await change(with: access, in: settings)
    }

    /// load tells a change of key left under way, by this device or another.
    public func load(with access: MachineAccess) async {
        guard phase == .idle, await access.isChangingKey(), phase == .idle else { return }
        phase = .pending([])
    }

    /// change changes the key on the machines of settings through access, or goes on with the change
    /// under way; the old key is kept until every machine has the new one.
    public func change(with access: MachineAccess, in settings: SettingsModel) async {
        guard phase != .changing else { return }
        phase = .changing
        triedWith = liveNow?() ?? []
        let current = settings.settings
        do {
            switch try await access.changeKey(current) {
            case .done:
                phase = .done
                waitingFor = []
            case .pending(let machineIDs):
                // A machine this version cannot read may have no id it can name.
                let names = machineIDs.map { id in current.machines.first { $0.id == id }?.name ?? id }
                phase = .pending(names.filter { !$0.isEmpty })
                waitingFor = Set(machineIDs.filter { !$0.isEmpty })
            }
        } catch {
            phase = .failed(KeyChangeFailure(error))
        }
        // A machine waited for that came live while the change ran goes on with it at once.
        if case .pending = phase, let live = liveNow?() {
            await resume(live: live, with: access, in: settings)
        }
    }

    /// message is what the settings say of a change not finished, nil when there is nothing to say.
    public func message(in locale: Locale = .current) -> String? {
        switch phase {
        case .pending(let names) where !names.isEmpty:
            let list = names.formatted(.list(type: .and).locale(locale))
            return String(
                localized: "Not reached yet: \(list). Your old key stays until they all have the new one.",
                bundle: #bundle, locale: locale)
        case .pending:
            return String(
                localized: "A change of key hasn’t reached every machine yet.", bundle: #bundle, locale: locale)
        case .failed(.keyNotKept):
            return String(
                localized: "Your new key can’t be kept: no keychain of this Mac takes it. Nothing changed.",
                bundle: #bundle, locale: locale)
        case .failed(.other):
            return String(localized: "The key couldn’t be changed.", bundle: #bundle, locale: locale)
        case .idle, .changing, .done:
            return nil
        }
    }
}

/// KeyChangeFailure is why a change of key could not start, nor go on.
public enum KeyChangeFailure: Equatable, Sendable {
    /// keyNotKept: no keychain of this Mac takes a new key; nothing changed.
    case keyNotKept
    /// other: anything else.
    case other

    /// KeyChangeFailure reads error, thrown by a change of key.
    public init(_ error: any Error) {
        self = (error as? RemoteMachineError) == .keyNotKept ? .keyNotKept : .other
    }
}
