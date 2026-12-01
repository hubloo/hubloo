import Foundation

/// The modules of the sessions: the blocks of the inspector, each a view the service computes.
extension Store {
    /// The blocks of the inspector of a session: the modules that have something to show, in their
    /// order.
    public func modules(for sessionID: String) -> [Hubloo_V1_ModuleState] {
        (modulesBySession.observed(sessionID)?.values ?? [:].values)
            .filter { $0.hasView && $0.view.component != nil }
            .sorted { ($0.order, $0.moduleID) < ($1.order, $1.moduleID) }
    }

    /// Runs the action actionID that the module moduleID offered in its view of the session
    /// sessionID, on the machine of that session. The service answers with a new state of the module.
    public func runModuleAction(sessionID: String, moduleID: String, actionID: String) async throws {
        try await client(for: sessionID).runModuleAction(sessionID: sessionID, moduleID: moduleID, actionID: actionID)
    }

    /// Keeps the state of a module unless a newer one is held: the service numbers them, and a replay
    /// may bring an older one again.
    func apply(_ module: Hubloo_V1_ModuleState) {
        if let held = modulesBySession[module.sessionID]?[module.moduleID], held.version >= module.version { return }
        modulesBySession[module.sessionID, default: [:]][module.moduleID] = module
        if let machineID = machineOfSession[module.sessionID] {
            markCache(machineID) { $0.modules.insert(module.sessionID) }
        }
    }
}
