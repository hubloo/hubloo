import Foundation

/// The directories of a machine, which the app browses for a machine whose disk the file panel of
/// the Mac does not reach (docs/remote.md, Directories).
extension ServiceClient {
    /// directories lists the directories inside path on the machine, sorted by name, those whose
    /// name starts with "." left out: path is absolute and clean, or empty for the home of the
    /// account of the service. The answer names the path it listed, the home for an empty one. A
    /// path that is not absolute, not clean or not a directory is answered 400, a missing one 404,
    /// one the service cannot read 403 (APIError).
    public func directories(in path: String) async throws -> Hubloo_V1_ListDirectoriesResponse {
        let query = path.isEmpty ? "" : "?path=" + Self.escapeQueryValue(path)
        return try await get("/v1/directories" + query)
    }
}

extension Store {
    /// directories lists the directories inside path on the machine machineID, as
    /// ServiceClient.directories(in:) does.
    public func directories(on machineID: String, in path: String) async throws -> Hubloo_V1_ListDirectoriesResponse {
        guard let machine = machines[machineID] else { throw StoreError.unknownMachine(machineID) }
        return try await machine.client.directories(in: path)
    }
}
