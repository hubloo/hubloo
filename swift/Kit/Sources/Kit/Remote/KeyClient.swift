import Foundation

/// The calls of the AccessService of a machine that keep the keys of the person (docs/remote.md).
extension ServiceClient {
    /// keys returns the keys of the person on the machine, the first registered first.
    public func keys() async throws -> [Hubloo_V1_UserKey] {
        let response: Hubloo_V1_ListKeysResponse = try await get("/v1/keys")
        return response.keys
    }

    /// addKey registers newKey for the person userID on the machine machineID, with the proof that the
    /// person holds it; the request is signed by a key the machine knows already. A key the person
    /// holds already is answered as it is; one another person holds, or one revoked, is refused with
    /// 409.
    @discardableResult
    public func addKey(_ newKey: PersonKey, machineID: String, userID: String) async throws -> Hubloo_V1_UserKey {
        var request = Hubloo_V1_AddKeyRequest()
        request.publicKey = newKey.publicKeyDER
        request.proof = try RemoteProof.addKey(machineID: machineID, userID: userID, newKey: newKey)
        let response: Hubloo_V1_AddKeyResponse = try await call("POST", "/v1/keys", body: request)
        return response.key
    }

    /// revokeKey revokes the key keyID of the person on the machine, which closes their streams: 404
    /// for a key that is not theirs, 409 for their last key.
    public func revokeKey(_ keyID: String) async throws {
        let _: Hubloo_V1_RevokeKeyResponse = try await call("DELETE", "/v1/keys/" + Self.escapePathSegment(keyID))
    }

    /// escapePathSegment escapes value for one segment of a path. A key id, base64url, needs none.
    static func escapePathSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathSegmentAllowed) ?? value
    }
}

extension CharacterSet {
    /// The characters a segment of a path keeps as they are.
    fileprivate static let urlPathSegmentAllowed = CharacterSet.urlPathAllowed.subtracting(
        CharacterSet(charactersIn: "/"))
}

/// KeyChange is where a change of key stands once it ran over the machines.
public enum KeyChange: Sendable, Equatable {
    /// done is a change over: every machine has the new key, the old ones are revoked everywhere and
    /// forgotten.
    case done
    /// pending lists the machines the change could not reach, in the order of the settings, or that
    /// this version cannot read: run it again once they are back, or from an app that reads them. The
    /// old keys are kept until then, and sign for the machines that lack the new one.
    case pending(machineIDs: [String])
}

/// KeyChangeClient changes the key of the person on their machines (docs/remote.md): it adds the new
/// key on every machine, signed with a key the machine knows, then, once every machine has it, revokes
/// every other key the person held when it started on each, signed with the new one, and forgets
/// those: a key another device made meanwhile stays for the next change. A change runs
/// again where it stopped: a machine that has the new key already is left as it is, and a key the
/// machine no longer knows counts as revoked. A machine of the settings this version cannot read, as
/// one a newer app reaches behind a gate this one does not know, gets nothing, so the change stays
/// pending and the old keys are kept: it knows only them.
public struct KeyChangeClient: Sendable {
    /// MakeTransport returns the transport of a machine, from its id and how it is reached, signing with
    /// a key alone.
    typealias MakeTransport = @Sendable (String, NetworkMachine, PersonKey) -> any Transport

    let keys: any UserKey
    let makeTransport: MakeTransport

    /// Creates the client that changes the key in keys, each machine reached through its network
    /// listener and its gate.
    public init(keys: any UserKey) {
        self.init(keys: keys) { machineID, machine, key in
            NetworkTransport(machine: machine, machineID: machineID, signingWith: key)
        }
    }

    init(keys: any UserKey, makeTransport: @escaping MakeTransport) {
        self.keys = keys
        self.makeTransport = makeTransport
    }

    /// run starts a change of key, or goes on with the one under way, over the machines of settings:
    /// the network machines, the others having no key to change, and those this version cannot read.
    public func run(on settings: AppSettings) async throws -> KeyChange {
        let targets = settings.machines.compactMap { entry -> Target? in
            guard case .network(let machine) = entry.transport else { return nil }
            return Target(id: entry.id, machine: machine)
        }
        let unreadable = settings.unreadableMachines.sorted { $0.position < $1.position }.map { machine in
            let object = try? JSONSerialization.jsonObject(with: Data(machine.json.utf8)) as? [String: Any]
            return object?["id"] as? String ?? ""
        }
        let new = try await keys.replaceKey().new
        let old = try await keys.heldKeys().filter { $0 != new }
        let lacking = await each(of: targets) { target in
            try await addNewKey(new, signingWithOneOf: old, on: target)
        }
        guard lacking.isEmpty, unreadable.isEmpty else { return .pending(machineIDs: lacking + unreadable) }
        let keeping = await each(of: targets) { target in
            for key in old { try await revoke(key, on: target, signingWith: new) }
        }
        guard keeping.isEmpty else { return .pending(machineIDs: keeping) }
        try await keys.forgetKeys(old)
        return .done
    }

    /// Target is a machine the change runs over.
    private struct Target: Sendable {
        let id: String
        let machine: NetworkMachine
    }

    private func client(of target: Target, signingWith key: PersonKey) -> ServiceClient {
        ServiceClient(transport: makeTransport(target.id, target.machine, key))
    }

    /// addNewKey makes sure the machine has new: asked with new, a machine that answers has it; else
    /// the first of old it answers adds it. Each key is asked with a GET first, which a machine that
    /// refuses the key never serves, so the POST that adds the key goes once, with a key it takes.
    private func addNewKey(_ new: PersonKey, signingWithOneOf old: [PersonKey], on target: Target) async throws {
        if let registered = try? await client(of: target, signingWith: new).keys(),
            registered.contains(where: { $0.keyID == new.keyID })
        {
            return
        }
        var failure: any Error = RemoteMachineError.noPersonKey
        for key in old {
            do {
                _ = try await client(of: target, signingWith: key).keys()
            } catch {
                failure = error
                continue
            }
            try await client(of: target, signingWith: key).addKey(
                new, machineID: target.id, userID: target.machine.userID)
            return
        }
        throw failure
    }

    /// revoke revokes key on the machine, signed with new; a key the machine no longer knows, or never
    /// knew, is revoked.
    private func revoke(_ key: PersonKey, on target: Target, signingWith new: PersonKey) async throws {
        do {
            try await client(of: target, signingWith: new).revokeKey(key.keyID)
        } catch let error as APIError where error.status == 404 {}
    }

    /// each runs body for every target at once and returns the ids of those it failed for, in their
    /// order.
    private func each(of targets: [Target], _ body: @escaping @Sendable (Target) async throws -> Void) async
        -> [String]
    {
        let failed = await withTaskGroup(of: String?.self) { group in
            for target in targets {
                group.addTask {
                    do {
                        try await body(target)
                        return nil
                    } catch {
                        return target.id
                    }
                }
            }
            var failed: Set<String> = []
            for await machineID in group { if let machineID { failed.insert(machineID) } }
            return failed
        }
        return targets.map(\.id).filter(failed.contains)
    }
}
