import Foundation

/// PairedMachine is a machine the person was just paired with.
public struct PairedMachine: Sendable, Equatable {
    /// user is the person the key belongs to on the machine.
    public let user: Hubloo_V1_User
    /// machine is the machine, its keys proven by the code.
    public let machine: Hubloo_V1_Machine
    /// entry is the machine as the settings keep it, its import offered already: the import of the
    /// history of the terminal is offered for the own Mac alone.
    public let entry: MachineEntry

    /// Creates a machine paired, for a fake in the tests of the screens.
    public init(user: Hubloo_V1_User, machine: Hubloo_V1_Machine, entry: MachineEntry) {
        self.user = user
        self.machine = machine
        self.entry = entry
    }
}

/// PairingClient pairs the key of the person with a machine, with a code `hubloo pair` made on it
/// (docs/remote.md): POST /v1/pair, unsigned, the only route a key the machine does not know reaches.
/// In mtls the handshake proves the key the code pins, and presents a certificate of the key being
/// paired. Behind Cloudflare nothing proves it before the answer: the machine answered must carry that
/// key, and a stream opened right after must prove it in its Hello, or the pairing fails and the
/// machine is not kept. In every mode the proof of the Hello of every stream checks it again.
public struct PairingClient: Sendable {
    /// Connect returns the transport that reaches the machine of a code, presenting key, without
    /// signing.
    typealias Connect = @Sendable (Hubloo_V1_PairingCode, PersonKey) throws -> any Transport
    /// ProveStream opens the stream of a machine just paired, signing with key, and closes it once its
    /// Hello proved the pinned key; it throws otherwise.
    typealias ProveStream =
        @Sendable (_ machine: NetworkMachine, _ machineID: String, _ key: PersonKey) async throws
        -> Void

    let keys: any UserKey
    /// deviceName names this device in the logs of the service.
    public let deviceName: String
    let connect: Connect
    let proveStream: ProveStream

    /// Creates the client that pairs the key of the person in keys, made on first use, from the device
    /// named deviceName, through gate: nothing stands in front of a machine by default.
    public init(keys: any UserKey, deviceName: String, gate: any Gate = OpenGate()) {
        self.init(
            keys: keys, deviceName: deviceName,
            connect: { code, key in
                guard let mode = code.networkMode else { throw RemoteMachineError.invalidPairingCode }
                let machine = NetworkMachine(
                    address: code.address, mode: mode, serverKeyID: code.serverKeyID, userID: "")
                return UnsignedTransport(
                    channel: try RemoteChannel(machine: machine, gate: gate, timeout: .seconds(30)), key: key)
            },
            proveStream: { machine, machineID, key in
                let stream = NetworkStreamTransport(
                    machine: machine, machineID: machineID, signingWith: key, gate: gate)
                try await stream.connect().close()
            })
    }

    init(keys: any UserKey, deviceName: String, connect: @escaping Connect, proveStream: @escaping ProveStream) {
        self.keys = keys
        self.deviceName = deviceName
        self.connect = connect
        self.proveStream = proveStream
    }

    /// pair pairs the key of the person with the machine of code, which serves once, and returns the
    /// person, the machine and its entry for the settings. A code that names nobody makes a new person
    /// the machine names after displayName, the first name of the profile, or finds the person who
    /// holds the key already. It throws the APIError the machine answers, such as 401 for a code used,
    /// expired or mistyped, and RemoteMachineError.serverKeyMismatch, .invalidServerKeys or
    /// .serverProofMismatch when the machine does not prove the key the code pins.
    public func pair(_ code: Hubloo_V1_PairingCode, displayName: String = "") async throws -> PairedMachine {
        guard let mode = code.networkMode else { throw RemoteMachineError.invalidPairingCode }
        let key = try await keys.key()
        var request = Hubloo_V1_PairRequest()
        request.codeID = code.codeID
        request.publicKey = key.publicKeyDER
        request.deviceName = deviceName
        request.displayName = displayName
        request.proof = RemoteProof.pairing(
            secret: code.secret, codeID: code.codeID, serverKeyID: code.serverKeyID, personKeyID: key.keyID)
        let client = ServiceClient(transport: try connect(code, key))
        let response: Hubloo_V1_PairResponse = try await client.call("POST", "/v1/pair", body: request)
        guard response.machine.hasKeys else { throw RemoteMachineError.invalidServerKeys }
        _ = try SecretSealer(keys: response.machine.keys, pinnedKeyID: code.serverKeyID)
        let network = NetworkMachine(
            address: code.address, mode: mode, serverKeyID: code.serverKeyID, userID: response.user.id)
        if mode == .cloudflare { try await proveStream(network, response.machine.id, key) }
        return PairedMachine(
            user: response.user, machine: response.machine,
            entry: MachineEntry(
                id: response.machine.id, name: response.machine.name, transport: .network(network),
                importOffered: true))
    }
}

/// UnsignedTransport sends requests on a channel presenting key, without signing them: only the
/// pairing does.
struct UnsignedTransport: Transport {
    let channel: RemoteChannel
    let key: PersonKey

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try await channel.exchange(request, presenting: key)
    }
}
