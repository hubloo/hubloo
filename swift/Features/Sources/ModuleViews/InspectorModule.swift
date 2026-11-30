import Kit

/// InspectorModule is a block of the inspector: what one module shows for one session.
public struct InspectorModule: Identifiable, Equatable, Sendable {
    /// The module, such as git or ci.
    public var moduleID: String
    /// The session the module shows.
    public var sessionID: String
    /// The version of the state the block was drawn from.
    public var version: Int64
    /// The place of the block in the inspector, the smallest first.
    public var order: Int32
    /// What the block draws.
    public var root: ModuleNode

    public var id: String { "\(sessionID)/\(moduleID)" }

    /// The action of button, run by this module for this session.
    public func action(_ button: ModuleActionButton) -> ModuleAction {
        ModuleAction(sessionID: sessionID, moduleID: moduleID, actionID: button.actionID)
    }

    /// The blocks of states in the order of the service: by order, then by module so two blocks of
    /// the same order never swap. Only the highest version of a module counts, and a module with
    /// nothing to draw has no block.
    public static func blocks(_ states: some Sequence<Hubloo_V1_ModuleState>) -> [InspectorModule] {
        var latest: [String: Hubloo_V1_ModuleState] = [:]
        for state in states {
            let key = "\(state.sessionID)/\(state.moduleID)"
            if let current = latest[key], current.version >= state.version { continue }
            latest[key] = state
        }
        return latest.values
            .compactMap(InspectorModule.init)
            .sorted { ($0.order, $0.moduleID, $0.sessionID) < ($1.order, $1.moduleID, $1.sessionID) }
    }

    /// The block of state, nil when it has nothing to draw.
    init?(_ state: Hubloo_V1_ModuleState) {
        guard !state.moduleID.isEmpty, state.hasView, let root = ModuleNode(state.view) else { return nil }
        self.init(
            moduleID: state.moduleID, sessionID: state.sessionID, version: state.version, order: state.order,
            root: root)
    }

    init(moduleID: String, sessionID: String, version: Int64, order: Int32, root: ModuleNode) {
        self.moduleID = moduleID
        self.sessionID = sessionID
        self.version = version
        self.order = order
        self.root = root
    }
}

/// ModuleAction is an action a module offered in its view, for one session.
public struct ModuleAction: Hashable, Sendable {
    /// The session the action runs for.
    public var sessionID: String
    /// The module that offers the action.
    public var moduleID: String
    /// The action, as the module named it.
    public var actionID: String

    /// The action actionID of the module moduleID for the session sessionID.
    public init(sessionID: String, moduleID: String, actionID: String) {
        self.sessionID = sessionID
        self.moduleID = moduleID
        self.actionID = actionID
    }
}
