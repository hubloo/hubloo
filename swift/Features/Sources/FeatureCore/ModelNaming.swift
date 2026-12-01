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
    /// The context window the identifier asks for, such as 1M for [1m]; nil for the usual one.
    public let contextWindow: String?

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
        contextWindow = ModelNaming.contextWindow(of: id)
    }

    /// Whether the session runs this model when its setting is value: its identifier, or the one
    /// its alias stands for.
    public func matches(_ value: String) -> Bool {
        !value.isEmpty && (id == value || resolvedID == value)
    }

    /// The label of the model: "Opus 5.5", "Opus 5.5 · 1M" with a context window of a million tokens.
    public var title: String {
        let name = version.isEmpty ? family : "\(family) \(version)"
        return contextWindow.map { "\(name) · \($0)" } ?? name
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
        let lowered = withoutContextWindow(id).lowercased()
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

    /// The context window an identifier asks for after its name, such as 1M for claude-opus-5-5[1m];
    /// nil when it asks for none.
    static func contextWindow(of id: String) -> String? {
        guard id.hasSuffix("]"), let open = id.lastIndex(of: "[") else { return nil }
        let window = id[id.index(after: open)..<id.index(before: id.endIndex)].uppercased()
        return window.isEmpty ? nil : window
    }

    /// The identifier without the context window it asks for.
    static func withoutContextWindow(_ id: String) -> String {
        guard contextWindow(of: id) != nil, let open = id.lastIndex(of: "[") else { return id }
        return String(id[..<open])
    }

    /// The label of the model of the identifier id, as the menu of models names it when it lists
    /// it: "Opus 5.5 · 1M" for claude-opus-5-5[1m].
    public static func title(of id: String, in models: [ModelChoice]) -> String {
        if let listed = models.first(where: { $0.id == id }) { return listed.title }
        let bare = withoutContextWindow(id)
        if let alias = models.first(where: { $0.matches(bare) && $0.contextWindow == nil }) {
            let window = contextWindow(of: id)
            let name = alias.version.isEmpty ? alias.family : "\(alias.family) \(alias.version)"
            return window.map { "\(name) · \($0)" } ?? name
        }
        return choice(for: id).title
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

    /// efforts are the efforts the model current takes, a context window aside, nil when models do
    /// not say.
    public static func efforts(of current: String, in models: [ModelChoice]) -> [String]? {
        let bare = ModelNaming.withoutContextWindow(current)
        return
            (models.first { $0.id == current } ?? models.first { $0.matches(current) }
            ?? models.first { $0.matches(bare) })?.efforts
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

/// ShownSettings are the model and the effort a session shows: those it names, else those its
/// machine runs it with, which a setting left to the machine resolves to. A session never shows a
/// default whose value it does not know: nil leaves the chip to its placeholder until the machine
/// tells.
public enum ShownSettings {
    /// The heading of the entries that leave a setting to the settings of Claude Code on the
    /// machine, and the note beside the value they resolve to.
    public static var configTitle: String { String(localized: "Claude Code config", bundle: #bundle) }

    /// The label of the model a session runs: the one it names, else the one its machine runs it
    /// with, as its agent or the menu of its machine tells it.
    public static func model(named: String, defaults: ModelDefaults?, in models: [ModelChoice]) -> String? {
        if !named.isEmpty { return ModelNaming.title(of: named, in: models) }
        return defaults.map { ModelNaming.title(of: $0.model, in: models) }
    }

    /// The label of the effort a session runs with: the one it names, else the one its machine
    /// gives it (see machineEffort).
    public static func effort(named: String, model: String, defaults: ModelDefaults?, running: String?) -> String? {
        let effort =
            !named.isEmpty ? named : machineEffort(model: model, effort: named, defaults: defaults, running: running)
        return effort.map(title(ofEffort:))
    }

    /// The effort the machine gives a session that names none: the one its agent says it runs
    /// with, when one runs with none named; else, for a session that names no model either, the
    /// default effort of the machine; nil while unknown, as for a chosen model no agent runs yet.
    public static func machineEffort(model: String, effort: String, defaults: ModelDefaults?, running: String?)
        -> String?
    {
        let machine =
            effort.isEmpty
            ? running ?? (model.isEmpty ? defaults?.effort : nil) : (model.isEmpty ? defaults?.effort : nil)
        guard let machine, !machine.isEmpty else { return nil }
        return machine
    }

    /// What the chip of a model shows: the model a setting names, else the one the machine runs, in
    /// grey while it is the last known default the machine no longer confirms.
    public static func modelLabel(named: String, defaults: ModelDefaults?, current: Bool, in models: [ModelChoice])
        -> ChipLabel
    {
        label(model(named: named, defaults: defaults, in: models), fromDefaults: named.isEmpty, current: current)
    }

    /// What the chip of an effort shows, as that of the model, for a setting no agent runs yet.
    public static func effortLabel(named: String, model: String, defaults: ModelDefaults?, current: Bool) -> ChipLabel {
        label(
            effort(named: named, model: model, defaults: defaults, running: nil),
            fromDefaults: named.isEmpty && model.isEmpty, current: current)
    }

    /// The label of a chip showing text, tentative when it comes from defaults no longer current.
    static func label(_ text: String?, fromDefaults: Bool, current: Bool) -> ChipLabel {
        guard let text, fromDefaults, !current else { return .known(text) }
        return .tentative(text)
    }

    /// The entries of a menu of the models, after the entry that leaves the model to the settings
    /// of Claude Code, in its own section: titled with the model they resolve to beside a note, such
    /// as Opus 5.5 · 1M for opus[1m], or with the note alone while unknown. Always there, it is the
    /// way back to the settings once a model was chosen.
    public static func modelOptions(
        _ options: [MenuOption<String>], defaults: ModelDefaults?, in models: [ModelChoice]
    ) -> [MenuOption<String>] {
        [configOption(defaults.map { ModelNaming.title(of: $0.model, in: models) })] + options
    }

    /// The entries of a menu of the efforts, after the entry that leaves the effort to the settings
    /// of Claude Code, in its own section, titled as that of the models (see modelOptions).
    public static func effortOptions(_ options: [MenuOption<String>], machine: String?) -> [MenuOption<String>] {
        let heading = String(localized: "Effort", bundle: #bundle)
        return [configOption(machine.map(title(ofEffort:)))]
            + options.map {
                MenuOption($0.id, title: $0.title, subtitle: $0.subtitle, section: heading, group: $0.group)
            }
    }

    /// The entry that leaves a setting to the settings of Claude Code, which resolve to resolved.
    static func configOption(_ resolved: String?) -> MenuOption<String> {
        MenuOption(
            "", title: resolved ?? configTitle, subtitle: resolved == nil ? nil : configTitle, section: configTitle)
    }

    /// The label of an effort.
    static func title(ofEffort effort: String) -> String {
        Kit.Effort(rawValue: effort)?.title ?? effort
    }
}
