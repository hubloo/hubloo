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

/// ModelNaming reads the identifiers of the models into the provider, family and version the menu
/// orders.
public enum ModelNaming {
    /// The families from the most to the least capable; unknown families come after, by name.
    static let familyRank = ["Fable", "Opus", "Sonnet", "Haiku"]

    /// The model of the given identifier: "claude-sonnet-4-5-20250929" is Sonnet 4.5 of the
    /// provider Claude; an identifier it cannot read keeps itself as its family, under "Autres".
    public static func choice(for id: String) -> ModelChoice {
        let lowered = id.lowercased()
        let parts = lowered.split(separator: "-").filter { $0 != "claude" }
        guard let family = parts.first(where: { $0.allSatisfy(\.isLetter) }) else {
            return ModelChoice(
                id: id, provider: lowered.hasPrefix("claude") ? "Claude" : "Autres", family: id, version: "")
        }
        // An alias such as opus names a family of Claude on its own.
        let known = familyRank.contains(family.prefix(1).uppercased() + family.dropFirst())
        let provider = lowered.hasPrefix("claude") || known ? "Claude" : "Autres"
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

/// ModelMenu builds the entries of a menu of the models, the chip of the composer as the menus of
/// the settings and of a new session.
public enum ModelMenu {
    /// options are the entries of models: by provider, then by family, current always among them.
    /// When current is what an alias stands for, the first such alias is checked as current.
    public static func options(_ models: [ModelChoice], current: String) -> [MenuOption<String>] {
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
        return ModelNaming.ordered(models).map {
            MenuOption($0.id, title: $0.title, section: $0.provider, group: $0.family)
        }
    }

    /// efforts are the efforts the model current takes, nil when models do not say.
    public static func efforts(of current: String, in models: [ModelChoice]) -> [String]? {
        (models.first { $0.id == current } ?? models.first { $0.matches(current) })?.efforts
    }

    /// offered are the efforts a menu offers: those levels names, and current, every effort when
    /// levels are unknown.
    public static func offered(levels: [String]?, current: String) -> [Kit.Effort] {
        Kit.Effort.allCases.filter { effort in
            guard let levels, !levels.isEmpty else { return true }
            return levels.contains(effort.rawValue) || effort.rawValue == current
        }
    }
}

/// MachineModels asks a machine for the models its sessions may run. The service lists them for a
/// session, the agent of which answers: the menus that set the model before any session, those of
/// the settings and of a new session, ask through a session of the machine.
public enum MachineModels {
    /// session is the session whose agent answers for machineID, any machine when nil: the latest
    /// one changed, an archived or imported one only when there is no other, never a sub-agent.
    public static func session(on machineID: String?, among sessions: [Hubloo_V1_Session]) -> String? {
        sessions
            .filter { $0.parentSessionID.isEmpty && (machineID == nil || $0.machineID == machineID) }
            .max { lhs, rhs in
                let lhsRank = (lhs.archived || lhs.imported) ? 0 : 1
                let rhsRank = (rhs.archived || rhs.imported) ? 0 : 1
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                return lhs.updateTime.date < rhs.updateTime.date
            }?
            .id
    }

    /// load returns the models of machineID, any machine when nil, as the service lists them; empty
    /// when it has no session or cannot answer, for the menu to fall back to its own list.
    @MainActor
    public static func load(on machineID: String?, from store: Store) async -> [ModelChoice] {
        guard let sessionID = session(on: machineID, among: store.sessions(includeArchived: true)),
            let models = try? await store.models(for: sessionID)
        else { return [] }
        return models.map(ModelNaming.choice(for:))
    }
}
