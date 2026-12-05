import Foundation

/// The calls of the ProjectService of a machine.
extension ServiceClient {
    /// inspectFolder returns what the folder at path is on the machine: its path through its links,
    /// whether it exists, where it lies in its git repository and its branch, and, with worksites,
    /// the worksites the providers of the machine would prepare for a session in it, which may take
    /// the machine seconds. A service older than the worksites answers none.
    public func inspectFolder(_ path: String, worksites: Bool = false) async throws
        -> Hubloo_V1_InspectFolderResponse
    {
        try await get("/v1/folders/inspect?path=" + Self.escapeQueryValue(path) + (worksites ? "&worksites=true" : ""))
    }
}
