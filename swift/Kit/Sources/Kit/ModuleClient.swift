/// The calls of the ModuleService of a machine: the buttons of the views of the modules.
extension ServiceClient {
    /// Runs the action actionID that the module moduleID offered in its view of the session sessionID.
    public func runModuleAction(sessionID: String, moduleID: String, actionID: String) async throws {
        var request = Hubloo_V1_RunModuleActionRequest()
        request.sessionID = sessionID
        request.moduleID = moduleID
        request.actionID = actionID
        let _: Hubloo_V1_RunModuleActionResponse = try await call(
            "POST", Self.sessionPath(sessionID, "modules", moduleID, "actions", actionID), body: request)
    }
}
