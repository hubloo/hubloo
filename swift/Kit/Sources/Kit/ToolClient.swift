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
}
