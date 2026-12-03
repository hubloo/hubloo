import Foundation

/// NetworkTransport reaches the API of a machine through its network listener (docs/remote.md): each
/// request goes on a connection of its own, through the gate of the machine, signed by the key of the
/// person for that machine alone.
public struct NetworkTransport: Transport {
    /// machine is how the machine is reached.
    public let machine: NetworkMachine
    /// machineID is the identifier of the machine, which every request names.
    public let machineID: String
    let keys: SigningKeys
    let gate: any Gate
    /// timeout bounds a request, from connecting to the end of the answer.
    public let timeout: Duration

    /// Creates the transport of machine, named machineID, signing with the key of the person in keys,
    /// through gate, or the gate of the machine when nil. During a change of key, a request the machine
    /// refuses goes again with the previous key.
    public init(
        machine: NetworkMachine, machineID: String, keys: any UserKey, gate: (any Gate)? = nil,
        timeout: Duration = .seconds(30)
    ) {
        self.init(
            machine: machine, machineID: machineID, keys: .person(keys), gate: gate ?? machine.gate.gate(),
            timeout: timeout)
    }

    /// Creates the transport of machine, named machineID, signing with key alone, through gate, or the
    /// gate of the machine when nil.
    public init(
        machine: NetworkMachine, machineID: String, signingWith key: PersonKey, gate: (any Gate)? = nil,
        timeout: Duration = .seconds(30)
    ) {
        self.init(
            machine: machine, machineID: machineID, keys: .only(key), gate: gate ?? machine.gate.gate(),
            timeout: timeout)
    }

    init(machine: NetworkMachine, machineID: String, keys: SigningKeys, gate: any Gate, timeout: Duration) {
        self.machine = machine
        self.machineID = machineID
        self.keys = keys
        self.gate = gate
        self.timeout = timeout
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let channel = try RemoteChannel(machine: machine, gate: gate, timeout: timeout)
        return try await Self.send(request, on: channel, machineID: machineID, keys: keys)
    }

    /// send sends request on channel, signed for machineID with the first of keys the machine takes. A
    /// 401 answers before the machine serves anything, and so does a refusal of the key before the
    /// request leaves: another key may send it again. A request that failed once written goes again
    /// only when sending it twice changes nothing, a GET or a HEAD: anything else, as a message, the
    /// machine may have served already.
    static func send(
        _ request: HTTPRequest, on channel: RemoteChannel, machineID: String, keys: SigningKeys
    ) async throws -> HTTPResponse {
        let idempotent = ["GET", "HEAD"].contains(request.method.uppercased())
        return try await keys.first(
            { key in
                let signer = RequestSigner(machineID: machineID, key: key)
                let written = WriteMark()
                do {
                    return try await channel.exchange(request, presenting: key, sign: signer.sign, written: written)
                } catch {
                    guard written.isSet, !idempotent else { throw error }
                    throw Unretryable(error: error)
                }
            }, refused: { $0.status == 401 })
    }
}
