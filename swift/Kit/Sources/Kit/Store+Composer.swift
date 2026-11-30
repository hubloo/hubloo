/// The menus of the composer, asked of the machine of each session. The Store keeps none of them:
/// the composer asks when it opens a menu.
extension Store {
    /// The models the agent of a session can switch to, in the order of the menu.
    public func models(for sessionID: String) async throws -> [Hubloo_V1_Model] {
        try await client(for: sessionID).listModels(sessionID)
    }

    /// The slash commands and the skills the agent of a session offers.
    public func commands(for sessionID: String) async throws -> [Hubloo_V1_Command] {
        try await client(for: sessionID).listCommands(sessionID)
    }

    /// The files and folders of the folder of a session that match query, the best first, limit of
    /// them at most.
    public func suggestFiles(for sessionID: String, query: String, limit: Int32) async throws
        -> [Hubloo_V1_FileSuggestion]
    {
        try await client(for: sessionID).suggestFiles(sessionID, query: query, limit: limit)
    }
}
