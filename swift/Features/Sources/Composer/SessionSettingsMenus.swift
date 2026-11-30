import DesignSystem
import FeatureCore
import Foundation
import Kit

/// ModelCatalog gives the models a session may switch to.
@MainActor
public protocol ModelCatalog {
    /// The models, in any order, for the session sessionID.
    func models(for sessionID: String) async -> [ModelChoice]
}

/// StoreModelCatalog asks the machine of the session for its models. When the machine cannot
/// answer, it offers the models the sessions of the Store run with.
public struct StoreModelCatalog: ModelCatalog {
    let store: Store

    public init(store: Store) {
        self.store = store
    }

    public func models(for sessionID: String) async -> [ModelChoice] {
        if let models = try? await store.models(for: sessionID), !models.isEmpty {
            return models.map(ModelNaming.choice(for:))
        }
        return ModelNaming.choices(ids: store.sessions(includeArchived: true).map(\.settings.model))
    }
}

/// SessionSettingsMenus builds the entries of the three chips of the composer from the values the
/// service expects: the effort and the permission mode of Kit, and the models of a catalog.
public enum SessionSettingsMenus {
    /// The label of a setting the session leaves to the default of its machine.
    public static let defaultTitle = "Par défaut"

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
        case .acceptEdits: "Accepter les modifs"
        case .default: "Demander"
        case .bypassPermissions: "Bypass permissions"
        }
    }

    /// The mode a session runs in: an empty or unknown value is fallback, by default the mode the
    /// agent starts in when it is given none, Demander.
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

    /// The entries of the effort chip; an effort left to the machine reads as its default. When the
    /// efforts the model takes are known, the menu offers those, and the current one.
    public static func effortOptions(current: String, levels: [String]? = nil) -> [MenuOption<String>] {
        let offered = Kit.Effort.allCases.filter { effort in
            guard let levels, !levels.isEmpty else { return true }
            return levels.contains(effort.rawValue) || effort.rawValue == current
        }
        let efforts = offered.map { MenuOption($0.rawValue, title: title(of: $0)) }
        return Kit.Effort(rawValue: current) == nil ? [MenuOption(current, title: defaultTitle)] + efforts : efforts
    }

    /// The entries of the mode chip.
    public static var modeOptions: [MenuOption<String>] {
        modes.map { MenuOption($0.rawValue, title: title(of: $0)) }
    }

    /// The entries of the model chip: by provider, then by family, the current model always in it.
    /// A session that runs the model an alias stands for checks that alias.
    public static func modelOptions(_ models: [ModelChoice], current: String) -> [MenuOption<String>] {
        var models = models
        if !current.isEmpty, !models.contains(where: { $0.id == current }) {
            if let index = models.firstIndex(where: { $0.matches(current) }) {
                let alias = models[index]
                models[index] = ModelChoice(
                    id: current, provider: alias.provider, family: alias.family, version: alias.version,
                    resolvedID: alias.resolvedID, order: alias.order, efforts: alias.efforts)
            } else {
                models.append(ModelNaming.choice(for: current))
            }
        }
        let options = ModelNaming.ordered(models).map {
            MenuOption($0.id, title: $0.title, section: $0.provider, group: $0.family)
        }
        return current.isEmpty ? [MenuOption("", title: defaultTitle)] + options : options
    }

    /// The efforts the model current takes, nil when the menu does not know it.
    public static func efforts(of current: String, in models: [ModelChoice]) -> [String]? {
        (models.first { $0.id == current } ?? models.first { $0.matches(current) })?.efforts
    }
}
