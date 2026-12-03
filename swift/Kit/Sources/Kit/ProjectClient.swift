import Foundation

/// The calls of the ProjectService of a machine.
extension ServiceClient {
    /// inspectFolder returns what the folder at path is on the machine: its path through its links,
    /// whether it exists, and where it lies in its git repository.
    public func inspectFolder(_ path: String) async throws -> Hubloo_V1_InspectFolderResponse {
        try await get("/v1/folders/inspect?path=" + Self.escapeQueryValue(path))
    }
}
