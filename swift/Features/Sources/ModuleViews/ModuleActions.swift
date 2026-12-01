import Kit
import Observation
import SwiftUI

/// ModuleActions runs the actions of the buttons of the views of the modules, and knows which ones
/// are running so their buttons wait. The service answers an action with a new state of the module,
/// which redraws its block: nothing else changes here.
@MainActor @Observable
public final class ModuleActions {
    /// The actions running now.
    public private(set) var running: Set<ModuleAction> = []
    /// The last action that failed, and why, for the app to report it; cleared when an action
    /// starts.
    public private(set) var lastFailure: (action: ModuleAction, error: any Error)?

    @ObservationIgnored private let run: @Sendable (ModuleAction) async throws -> Void

    /// Actions run by run, such as a call to the service of the machine.
    public init(run: @escaping @Sendable (ModuleAction) async throws -> Void) {
        self.run = run
    }

    /// Actions run by the service client reaches.
    public convenience init(client: ServiceClient) {
        self.init { action in
            try await client.runModuleAction(
                sessionID: action.sessionID, moduleID: action.moduleID, actionID: action.actionID)
        }
    }

    /// The tooltip of the failure of action when it is the last one that failed, nil otherwise: the
    /// button shows a failure icon, and the reason only under the pointer.
    public func failureHelp(_ action: ModuleAction) -> String? {
        guard let failure = lastFailure, failure.action == action else { return nil }
        if let error = failure.error as? APIError, !error.message.isEmpty {
            return String(localized: "Failed: \(error.message)", bundle: #bundle)
        }
        return String(localized: "Failed", bundle: #bundle)
    }

    /// Whether action is running.
    public func isRunning(_ action: ModuleAction) -> Bool {
        running.contains(action)
    }

    /// Starts action, unless it already runs: a second click while it runs does nothing.
    public func start(_ action: ModuleAction) {
        guard !running.contains(action) else { return }
        running.insert(action)
        lastFailure = nil
        Task { await finish(action) }
    }

    /// Runs action, which start has marked running, then marks it done.
    func finish(_ action: ModuleAction) async {
        defer { running.remove(action) }
        do {
            try await run(action)
            if lastFailure?.action == action { lastFailure = nil }
        } catch {
            lastFailure = (action, error)
        }
    }

    /// Runs action to its end, unless it already runs.
    public func perform(_ action: ModuleAction) async {
        guard !running.contains(action) else { return }
        running.insert(action)
        lastFailure = nil
        await finish(action)
    }
}

extension EnvironmentValues {
    /// The actions the buttons of the views of the modules run; their buttons do nothing without.
    @Entry public var moduleActions: ModuleActions?
}
