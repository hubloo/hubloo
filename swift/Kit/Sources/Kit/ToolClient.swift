import Foundation

/// The tools of a machine: the programs installed there that its service relies on, such as
/// Colony (docs/tools.md).
extension ServiceClient {
    /// tools lists the tools installed on the machine, by name, each with the code of the problem
    /// that keeps the service from using it, empty when it uses it. A service older than the route
    /// answers 404 (APIError).
    public func tools() async throws -> [Hubloo_V1_Tool] {
        let response: Hubloo_V1_ListToolsResponse = try await get("/v1/machine/tools")
        return response.tools
    }

    /// joinTimeout bounds the join of a tool: the service gives the tool 45 seconds to reach its
    /// server, past the 30 the transports wait for any other request.
    public static let joinTimeout = Duration.seconds(60)

    /// joinTool joins the asking user to the server of the tool the request names, with the pairing
    /// code it carries, within joinTimeout, and returns the tool as the user now sees it. The service
    /// answers an APIError: 404 for a tool it does not know or that is not per user, 400 for a code the
    /// server of the tool refused (the stable code of the tool in APIError.code), 409 for a tool the
    /// machine cannot join with as it stands (not installed, too old, or with its home to mend), 503
    /// for a server of the tool that does not answer.
    public func joinTool(_ request: Hubloo_V1_JoinToolRequest) async throws -> Hubloo_V1_Tool {
        let response: Hubloo_V1_JoinToolResponse = try await call(
            "POST", "/v1/machine/tools/\(request.name)/join", body: request, timeout: Self.joinTimeout)
        return response.tool
    }
}

extension Hubloo_V1_JoinToolRequest {
    /// Creates the request that joins the tool name with code, as machine takes it (docs/remote.md,
    /// Sealed secrets): the code sealed for its service whenever it gives its keys, once
    /// SecretSealer.of(_:pinnedKeyID:overSocket:) proved them, and in clear only to a service without
    /// keys reached over its socket, overSocket. Keys that fail their checks throw
    /// RemoteMachineError, and no request is made.
    public init(name: String, code: String, for machine: Hubloo_V1_Machine, pinnedKeyID: String?, overSocket: Bool)
        throws
    {
        self.init()
        self.name = name
        if let sealer = try SecretSealer.of(machine, pinnedKeyID: pinnedKeyID, overSocket: overSocket) {
            sealedCode = try sealer.seal(code: code)
        } else {
            self.code = code
        }
    }
}

extension Store {
    /// tools returns the tools of the machine machineID, nil until loadTools(of:) read them.
    public func tools(of machineID: String) -> [Hubloo_V1_Tool]? {
        toolsByMachine[machineID]
    }

    /// loadTools reads the tools of the machine machineID again. A read that fails forgets those
    /// read before, which may no longer be true.
    public func loadTools(of machineID: String) async throws {
        guard let machine = machines[machineID] else { throw StoreError.unknownMachine(machineID) }
        do {
            let read = try await machine.client.tools()
            // A machine forgotten meanwhile keeps nothing.
            guard machines[machineID] != nil else { return }
            toolsByMachine[machineID] = read
        } catch {
            toolsByMachine[machineID] = nil
            throw error
        }
    }

    /// joinTool joins the asking user to the server of the tool name on the machine machineID with
    /// the pairing code its server printed, and returns the tool as the user now sees it, which takes
    /// the place of the one read before. The code goes sealed for the service whose signing key has
    /// the key id pinnedKeyID, as the secrets of a session do (prepare(_:for:pinnedKeyID:)), in clear
    /// only to a service without keys reached through a socket of this Mac; keys that fail their
    /// checks throw RemoteMachineError, and the code does not leave. The store keeps nothing of the
    /// code.
    @discardableResult
    public func joinTool(_ name: String, on machineID: String, code: String, pinnedKeyID: String?) async throws
        -> Hubloo_V1_Tool
    {
        let (client, machine) = try await sealingTarget(machineID)
        let request = try Hubloo_V1_JoinToolRequest(
            name: name, code: code, for: machine, pinnedKeyID: pinnedKeyID, overSocket: reachesLocally(machineID))
        let tool = try await client.joinTool(request)
        // A machine forgotten meanwhile keeps nothing, and one whose tools were not read yet reads
        // them all as its page shows.
        guard machines[machineID] != nil, var tools = toolsByMachine[machineID] else { return tool }
        if let index = tools.firstIndex(where: { $0.name == tool.name }) {
            tools[index] = tool
        } else {
            tools.append(tool)
            tools.sort { $0.name < $1.name }
        }
        toolsByMachine[machineID] = tools
        return tool
    }
}
