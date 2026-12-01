import DesignSystem
import FeatureCore
import Foundation
import Kit

/// ModelCatalog gives the models a session may switch to.
@MainActor
public protocol ModelCatalog {
    /// The models, in any order, for the session sessionID.
    func models(for sessionID: String) async -> [ModelChoice]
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
        if let models = await store.refreshModels(for: sessionID), !models.isEmpty {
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

/// SessionSettingsMenus builds the entries of the three chips of the composer from the values the
/// service expects: the effort and the permission mode of Kit, and the models of a catalog.
public enum SessionSettingsMenus {
    /// The modes in the order of their menu, which ⇧Tab also follows.
    public static let modes: [Kit.PermissionMode] = [.auto, .plan, .acceptEdits, .default, .bypassPermissions]

    /// The label of an effort.
    public static func title(of effort: Kit.Effort) -> String {
        switch effort {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "XHigh"
        case .max: "Max"
        }
    }

    /// The label of a permission mode.
    public static func title(of mode: Kit.PermissionMode) -> String {
        switch mode {
        case .auto: "Auto"
        case .plan: "Plan"
        case .acceptEdits: String(localized: "Accept edits", bundle: #bundle)
        case .default: String(localized: "Ask", bundle: #bundle)
        case .bypassPermissions: "Bypass permissions"
        }
    }

    /// The mode a session runs in: an empty or unknown value is fallback, by default the mode the
    /// agent starts in when it is given none, Ask.
    public static func mode(_ value: String, default fallback: Kit.PermissionMode = .default) -> Kit.PermissionMode {
        Kit.PermissionMode(rawValue: value) ?? fallback
    }

    /// The mode ⇧Tab switches to: the next one of the menu, past Bypass permissions, which is only
    /// ever chosen from the menu.
    public static func mode(after current: Kit.PermissionMode) -> Kit.PermissionMode {
        let cycle = modes.filter { $0 != .bypassPermissions }
        let index = cycle.firstIndex(of: current) ?? -1
        return cycle[(index + 1) % cycle.count]
    }

    /// The entries of the effort chip, after the one that leaves the effort to the settings of Claude
    /// Code, which resolve to machine. When the efforts the model takes are known, the menu offers
    /// those, and the current one.
    public static func effortOptions(current: String, levels: [String]? = nil, machine: String? = nil)
        -> [MenuOption<String>]
    {
        ShownSettings.effortOptions(
            ModelMenu.offered(levels: levels, current: current).map { MenuOption($0.rawValue, title: title(of: $0)) },
            machine: machine)
    }

    /// The entries of the mode chip.
    public static var modeOptions: [MenuOption<String>] {
        modes.map { MenuOption($0.rawValue, title: title(of: $0)) }
    }

    /// The entries of the model chip: by provider, then by family, the current model always in it.
    /// A session that runs the model an alias stands for checks that alias. The entry that leaves
    /// the model to the settings of Claude Code comes first, checked while the session names none.
    public static func modelOptions(_ models: [ModelChoice], current: String, defaults: ModelDefaults? = nil)
        -> [MenuOption<String>]
    {
        ShownSettings.modelOptions(ModelMenu.options(models, current: current), defaults: defaults, in: models)
    }

    /// The efforts the model current takes, nil when the menu does not know it.
    public static func efforts(of current: String, in models: [ModelChoice]) -> [String]? {
        ModelMenu.efforts(of: current, in: models)
    }
}
