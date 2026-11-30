import DesignSystem
import Foundation
import Kit

/// ModelChoice is a model a session may switch to, with the provider, family and version its menu
/// orders it by.
public struct ModelChoice: Identifiable, Hashable, Sendable {
    /// The identifier the service expects, such as claude-opus-5-5.
    public let id: String
    /// The provider it is listed under.
    public let provider: String
    /// The family: "Fable", "Opus", "Sonnet", "Haiku".
    public let family: String
    /// The version, compared number by number.
    public let version: String
    /// The full identifier an alias such as opus stands for, empty when unknown.
    public let resolvedID: String
    /// The place of the model in the menu the service gave, nil for a model it did not list.
    public let order: Int?
    /// The efforts the model takes, nil when unknown.
    public let efforts: [String]?

    public init(
        id: String, provider: String, family: String, version: String, resolvedID: String = "", order: Int? = nil,
        efforts: [String]? = nil
    ) {
        self.id = id
        self.provider = provider
        self.family = family
        self.version = version
        self.resolvedID = resolvedID
        self.order = order
        self.efforts = efforts
    }

    /// Whether the session runs this model when its setting is value: its identifier, or the one
    /// its alias stands for.
    public func matches(_ value: String) -> Bool {
        !value.isEmpty && (id == value || resolvedID == value)
    }

    /// The label of the model: "Opus 5.5".
    public var title: String {
        version.isEmpty ? family : "\(family) \(version)"
    }
}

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

/// ModelNaming reads the identifiers of the models into the provider, family and version the menu
/// orders.
public enum ModelNaming {
    /// The families from the most to the least capable; unknown families come after, by name.
    static let familyRank = ["Fable", "Opus", "Sonnet", "Haiku"]

    /// The model of the given identifier: "claude-sonnet-4-5-20250929" is Sonnet 4.5 of the
    /// provider Claude; an identifier it cannot read keeps itself as its family, under "Autres".
    public static func choice(for id: String) -> ModelChoice {
        let lowered = id.lowercased()
        let provider = lowered.hasPrefix("claude") ? "Claude" : "Autres"
        let parts = lowered.split(separator: "-").filter { $0 != "claude" }
        guard let family = parts.first(where: { $0.allSatisfy(\.isLetter) }) else {
            return ModelChoice(id: id, provider: provider, family: id, version: "")
        }
        // A long number is the date of a snapshot, not a part of the version.
        let version = parts.filter { $0.allSatisfy(\.isNumber) && $0.count <= 2 }.joined(separator: ".")
        return ModelChoice(
            id: id, provider: provider, family: family.prefix(1).uppercased() + family.dropFirst(), version: version)
    }

    /// The model of the menu of the service: its family and version as the service read them,
    /// an alias titled by the name the agent gives it.
    public static func choice(for model: Hubloo_V1_Model) -> ModelChoice {
        let family = model.family.isEmpty ? "" : model.family.prefix(1).uppercased() + model.family.dropFirst()
        let shown = model.displayName.isEmpty ? model.id : model.displayName
        return ModelChoice(
            id: model.id, provider: providerTitle(model.provider), family: family.isEmpty ? shown : family,
            version: family.isEmpty ? "" : model.version, resolvedID: model.resolvedID, order: Int(model.order),
            efforts: model.effortLevels)
    }

    /// The heading of a provider in the menu.
    static func providerTitle(_ provider: String) -> String {
        switch provider {
        case "anthropic", "": "Claude"
        case "bedrock": "Amazon Bedrock"
        case "vertex": "Google Vertex AI"
        case "foundry": "Microsoft Foundry"
        default: provider
        }
    }

    /// The models of the given identifiers, without the empty and repeated ones.
    public static func choices(ids: [String]) -> [ModelChoice] {
        Set(ids.filter { !$0.isEmpty }).map(choice(for:))
    }

    /// The models in the order of their menu: the order the service gave, or by provider, then by
    /// family from the most to the least capable, then from the newest version.
    public static func ordered(_ models: [ModelChoice]) -> [ModelChoice] {
        models.sorted { lhs, rhs in
            if let lhsOrder = lhs.order, let rhsOrder = rhs.order { return lhsOrder < rhsOrder }
            if lhs.provider != rhs.provider {
                return lhs.provider == "Claude" || (rhs.provider != "Claude" && lhs.provider < rhs.provider)
            }
            let lhsRank = familyRank.firstIndex(of: lhs.family) ?? familyRank.count
            let rhsRank = familyRank.firstIndex(of: rhs.family) ?? familyRank.count
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            if lhs.family != rhs.family { return lhs.family < rhs.family }
            return isNewer(lhs.version, than: rhs.version)
        }
    }

    /// Whether a version is newer than another, comparing their numbers in order: 5.10 after 5.9.
    static func isNewer(_ lhs: String, than rhs: String) -> Bool {
        let lhsParts = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let rhsParts = rhs.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(lhsParts.count, rhsParts.count) {
            let lhsPart = index < lhsParts.count ? lhsParts[index] : 0
            let rhsPart = index < rhsParts.count ? rhsParts[index] : 0
            if lhsPart != rhsPart { return lhsPart > rhsPart }
        }
        return false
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
