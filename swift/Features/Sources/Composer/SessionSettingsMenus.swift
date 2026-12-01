import DesignSystem
import FeatureCore
import Foundation
import Kit

/// ModelCatalog gives the models a session may switch to.
@MainActor
public protocol ModelCatalog {
    /// The models, in any order, for the session sessionID.
    func models(for sessionID: String) async -> [ModelChoice]
    /// The models for the session sessionID, asked of its machine however recently they were, with
    /// what its agent now runs.
    func reloadModels(for sessionID: String) async -> [ModelChoice]
    /// The models last known for the session sessionID, shown at once while models(for:) asks
    /// again; nil when none are known.
    func keptModels(for sessionID: String) -> [ModelChoice]?
    /// The model and the effort the session sessionID runs with when it names none, as last known;
    /// nil while unknown.
    func keptDefaults(for sessionID: String) -> ModelDefaults?
    /// The effort the agent of the session sessionID runs with, as last known, when the session
    /// names none; nil while unknown.
    func keptRunningEffort(for sessionID: String) -> String?
    /// Whether the defaults kept for the session sessionID are those its machine told last.
    func defaultsAreCurrent(for sessionID: String) -> Bool
}

extension ModelCatalog {
    public func reloadModels(for sessionID: String) async -> [ModelChoice] { await models(for: sessionID) }
    public func keptModels(for sessionID: String) -> [ModelChoice]? { nil }
    public func keptDefaults(for sessionID: String) -> ModelDefaults? { nil }
    public func keptRunningEffort(for sessionID: String) -> String? { nil }
    public func defaultsAreCurrent(for sessionID: String) -> Bool { true }
}

/// StoreModelCatalog asks the machine of the session for its models, which the Store keeps and asks
/// again at most every Store.menuRefreshInterval. When the machine cannot answer and none are kept,
/// it offers the models the sessions of the Store run with.
public struct StoreModelCatalog: ModelCatalog {
    let store: Store

    public init(store: Store) {
        self.store = store
    }

    public func models(for sessionID: String) async -> [ModelChoice] {
        await models(for: sessionID, force: false)
    }

    public func reloadModels(for sessionID: String) async -> [ModelChoice] {
        await models(for: sessionID, force: true)
    }

    private func models(for sessionID: String, force: Bool) async -> [ModelChoice] {
        if let models = await store.refreshModels(for: sessionID, force: force), !models.isEmpty {
            return models.map(ModelNaming.choice(for:))
        }
        return ModelNaming.choices(ids: store.unorderedSessions().map(\.settings.model))
    }

    public func keptModels(for sessionID: String) -> [ModelChoice]? {
        guard let models = store.keptModels(for: sessionID), !models.isEmpty else { return nil }
        return models.map(ModelNaming.choice(for:))
    }

    public func keptDefaults(for sessionID: String) -> ModelDefaults? {
        store.keptModelDefaults(for: sessionID)
    }

    public func keptRunningEffort(for sessionID: String) -> String? {
        store.keptRunningEffort(for: sessionID)
    }

    public func defaultsAreCurrent(for sessionID: String) -> Bool {
        store.keptModelDefaultsAreCurrent(for: sessionID)
    }
}

/// SessionSettingsMenus builds the entries of the mode chip of the composer from the permission
/// modes of Kit, and the order ⇧Tab goes through them in.
public enum SessionSettingsMenus {
    /// The modes in the order of their menu, which ⇧Tab also follows.
    public static let modes: [Kit.PermissionMode] = [.auto, .plan, .acceptEdits, .default, .bypassPermissions]

    /// The label of a permission mode.
    public static func title(of mode: Kit.PermissionMode) -> String {
        switch mode {
        case .auto: "Auto"
        case .plan: "Plan"
        case .acceptEdits: String(localized: "Accept edits", bundle: #bundle)
        case .default: String(localized: "Ask", bundle: #bundle)
        case .bypassPermissions: String(localized: "Bypass Permissions", bundle: #bundle)
        }
    }

    /// The mode a session runs in: an empty or unknown value is fallback, by default the mode the
    /// agent starts in when it is given none, Ask.
    public static func mode(_ value: String, default fallback: Kit.PermissionMode = .default) -> Kit.PermissionMode {
        Kit.PermissionMode(rawValue: value) ?? fallback
    }

    /// The mode ⇧Tab switches to: the next one of the menu, past Bypass Permissions, which is only
    /// ever chosen from the menu.
    public static func mode(after current: Kit.PermissionMode) -> Kit.PermissionMode {
        let cycle = modes.filter { $0 != .bypassPermissions }
        let index = cycle.firstIndex(of: current) ?? -1
        return cycle[(index + 1) % cycle.count]
    }

    /// The entries of the mode chip.
    public static var modeOptions: [MenuOption<String>] {
        modes.map { MenuOption($0.rawValue, title: title(of: $0)) }
    }
}
