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

    /// The name of the model, its context window aside: "Opus 5.5".
    public var name: String {
        version.isEmpty ? family : "\(family) \(version)"
    }
}

/// ModelNaming reads the identifiers of the models into the provider, family and version the menu
/// orders.
public enum ModelNaming {
    /// The families from the most to the least capable; unknown families come after, by name.
    static let familyRank = ["Fable", "Opus", "Sonnet", "Haiku"]

    /// The provider of the models of Anthropic, listed first.
    static let anthropic = "Anthropic"

    /// The heading of the models of no provider the menu knows.
    static var other: String { String(localized: "Other", bundle: #bundle) }

    /// The model of the given identifier: "claude-sonnet-4-5-20250929" is Sonnet 4.5 of the
    /// provider Anthropic; an identifier it cannot read keeps itself as its family, under Other.
    public static func choice(for id: String) -> ModelChoice {
        let lowered = ContextWindow.base(of: id).lowercased()
        let parts = lowered.split(separator: "-").filter { $0 != "claude" }
        guard let family = parts.first(where: { $0.allSatisfy(\.isLetter) }) else {
            return ModelChoice(
                id: id, provider: lowered.hasPrefix("claude") ? anthropic : other, family: id, version: "")
        }
        // An alias such as opus names a family of Claude on its own.
        let known = familyRank.contains(family.prefix(1).uppercased() + family.dropFirst())
        let provider = lowered.hasPrefix("claude") || known ? anthropic : other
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
        case "anthropic", "": anthropic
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

    /// The models in the order of their menu: the order the service gave, or by provider, Anthropic
    /// first and Other last, then by family from the most to the least capable, then from the newest
    /// version.
    public static func ordered(_ models: [ModelChoice]) -> [ModelChoice] {
        ordered(models, other: other)
    }

    /// The models in the order of their menu, other being the heading of the models of no known
    /// provider: Anthropic first, then the providers by name, then other, whatever its name in the
    /// language of the app.
    static func ordered(_ models: [ModelChoice], other: String) -> [ModelChoice] {
        func rank(_ provider: String) -> Int {
            provider == anthropic ? 0 : provider == other ? 2 : 1
        }
        return models.sorted { lhs, rhs in
            if let lhsOrder = lhs.order, let rhsOrder = rhs.order { return lhsOrder < rhsOrder }
            if lhs.provider != rhs.provider {
                let lhsRank = rank(lhs.provider)
                let rhsRank = rank(rhs.provider)
                return lhsRank != rhsRank ? lhsRank < rhsRank : lhs.provider < rhs.provider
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

/// MachineModels asks a machine for the models its sessions may run. The service lists them for a
/// session, the agent of which answers: the menus that set the model before any session, those of
/// the settings and of a new session, ask through a session of the machine.
public enum MachineModels {
    /// load returns the models of machineID, any machine when nil, as the service lists them; empty
    /// when it has no session or cannot answer, for the menu to fall back to its own list. A machine
    /// whose sessions are all archived, which the Store reads on demand, answers through its latest.
    /// The model and the effort a session that names none runs with come with them, which the Store
    /// keeps.
    @MainActor
    public static func load(on machineID: String?, from store: Store) async -> [ModelChoice] {
        guard let sessionID = await store.answeringSessionID(on: machineID),
            let models = await store.refreshModels(for: sessionID)
        else { return [] }
        return models.map(ModelNaming.choice(for:))
    }

    /// defaults are the model and the effort a session that names none runs with on machineID, any
    /// machine when nil, as the Store last kept them; nil while no machine told.
    @MainActor
    public static func defaults(on machineID: String?, from store: Store) -> ModelDefaults? {
        store.keptModelDefaults(onMachine: machineID)
    }

    /// defaultsAreCurrent tells whether the defaults of machineID, any machine when nil, which
    /// defaults(on:from:) gives, were told by the last menu of the entry that holds them, rather than
    /// kept from an earlier one while the machine tells none.
    @MainActor
    public static func defaultsAreCurrent(on machineID: String?, from store: Store) -> Bool {
        store.keptMachineModelDefaults(onMachine: machineID)?.isCurrent ?? true
    }

    /// loadDefaults asks machineID, any machine when nil, for its models and its defaults, and asks
    /// again a few times, a pause apart, while it tells no defaults or none current; onAnswer gets
    /// each answer. The menus show the last known meanwhile.
    @MainActor
    public static func loadDefaults(
        on machineID: String?, from store: Store, attempts: Int = 4, pause: Duration = .seconds(Store.menuRetryDelay),
        onAnswer: ([ModelChoice]) -> Void
    ) async {
        for attempt in 0..<attempts {
            if attempt > 0 {
                let settled =
                    defaults(on: machineID, from: store) != nil && defaultsAreCurrent(on: machineID, from: store)
                guard !settled, (try? await Task.sleep(for: pause)) != nil else { return }
            }
            onAnswer(await load(on: machineID, from: store))
        }
    }
}
