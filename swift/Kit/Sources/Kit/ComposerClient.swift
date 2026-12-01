/// The calls of the SessionService that fill the menus of the composer: the models, the slash
/// commands and skills, and the files of a session.
extension ServiceClient {
    /// Returns the models the agent of a session can switch to, in the order of the menu. The
    /// service starts the agent to ask it when none runs and it has no answer kept.
    public func listModels(_ sessionID: String) async throws -> [Hubloo_V1_Model] {
        try await listModelMenu(sessionID).models
    }

    /// Returns the menu of the models of the agent of a session, with the model and the effort a
    /// session that names none runs with.
    public func listModelMenu(_ sessionID: String) async throws -> Hubloo_V1_ListModelsResponse {
        try await call("GET", Self.sessionPath(sessionID, "models"))
    }

    /// Returns the slash commands and the skills the agent of a session offers.
    public func listCommands(_ sessionID: String) async throws -> [Hubloo_V1_Command] {
        let response: Hubloo_V1_ListCommandsResponse = try await call(
            "GET", Self.sessionPath(sessionID, "commands"))
        return response.commands
    }

    /// Returns the files and folders of the folder of a session that match query, the best first,
    /// limit of them at most (0 for the default of the service).
    public func suggestFiles(_ sessionID: String, query: String, limit: Int32 = 0) async throws
        -> [Hubloo_V1_FileSuggestion]
    {
        var parameters: [String] = []
        if !query.isEmpty { parameters.append("query=" + Self.escapeQueryValue(query)) }
        if limit > 0 { parameters.append("limit=\(limit)") }
        let path = Self.sessionPath(sessionID, "files")
        let response: Hubloo_V1_SuggestFilesResponse = try await call(
            "GET", parameters.isEmpty ? path : path + "?" + parameters.joined(separator: "&"))
        return response.files
    }
}
