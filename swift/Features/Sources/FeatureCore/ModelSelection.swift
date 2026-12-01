import DesignSystem
import Foundation
import Kit

/// ContextWindow reads the context window of a model: the suffix of its name that Claude Code reads,
/// [1m], which opts some older models into a million tokens while the newer ones run with a million
/// natively, and the window the agent reports.
public enum ContextWindow {
    /// The suffix that asks for a million tokens.
    static let millionSuffix = "[1m]"

    /// The identifier id without the window it asks for: opus for opus[1m].
    public static func base(of id: String) -> String {
        guard id.hasSuffix("]"), let open = id.lastIndex(of: "["), open > id.startIndex else { return id }
        return String(id[..<open])
    }

    /// The suffix of the window the identifier id asks for, [1m]; empty when it asks for none.
    public static func suffix(of id: String) -> String {
        String(id[id.index(id.startIndex, offsetBy: base(of: id).count)...])
    }

    /// The label of a window of tokens, the same in every language: 1M, 200K.
    public static func title(of tokens: Int64) -> String {
        tokens >= 1_000_000 && tokens % 1_000_000 == 0
            ? "\(tokens / 1_000_000)M" : "\(Int64((Double(tokens) / 1_000).rounded()))K"
    }
}

/// ModelSetting is the model and the effort a session, a new session or the settings name; an empty
/// one is left to the config of Claude Code on the machine.
public struct ModelSetting: Equatable, Sendable {
    /// The model, such as opus.
    public var model: String
    /// The effort, such as high.
    public var effort: String

    public init(model: String = "", effort: String = "") {
        self.model = model
        self.effort = effort
    }

    /// Whether the setting names neither, following the config of Claude Code.
    public var followsConfig: Bool {
        model.isEmpty && effort.isEmpty
    }
}

/// ModelRow is a model of the picker: the entries of the menu that run one model, whatever the
/// window their names ask for, read as one model.
public struct ModelRow: Identifiable, Equatable, Sendable {
    /// The identifier the picker names: the entry of the menu without a window when there is one,
    /// else the one listed, such as claude-fable-5-2[1m].
    public let id: String
    /// The model as the menu lists it.
    public let choice: ModelChoice

    /// The rows of the models of a menu, in its order: its entries of one model make one row. A
    /// model the setting runs, shown, gets a row when the menu lists it not.
    static func rows(_ models: [ModelChoice], keeping shown: String?) -> [ModelRow] {
        var groups: [(key: String, variants: [ModelChoice])] = []
        for model in ModelNaming.ordered(models) {
            let key = ContextWindow.base(of: model.id).lowercased()
            if let index = groups.firstIndex(where: { $0.key == key }) {
                groups[index].variants.append(model)
            } else {
                groups.append((key, [model]))
            }
        }
        var rows = groups.map { group in
            let named = group.variants.first { ContextWindow.suffix(of: $0.id).isEmpty } ?? group.variants[0]
            return ModelRow(id: named.id, choice: named)
        }
        if let shown, !shown.isEmpty, row(for: shown, in: rows) == nil {
            rows.append(ModelRow(id: shown, choice: ModelNaming.choice(for: shown)))
        }
        return rows
    }

    /// The row the identifier id runs, its window aside: the row of that identifier, else the first
    /// whose alias stands for it.
    static func row(for id: String, in rows: [ModelRow]) -> ModelRow? {
        let base = ContextWindow.base(of: id).lowercased()
        guard !base.isEmpty else { return nil }
        return rows.first { ContextWindow.base(of: $0.id).lowercased() == base }
            ?? rows.first { $0.choice.resolvedID.lowercased() == base }
    }
}

/// ModelSelection is what the model picker of a session, of a new session or of the settings
/// shows, and what its choices name: the model and the effort the setting names, read against the
/// models of the machine and what the config of Claude Code there resolves to. A setting that names
/// none shows the values the machine runs it with, never a default whose value is unknown.
public struct ModelSelection: Sendable {
    /// What the setting names.
    public let setting: ModelSetting
    /// The model and the effort the machine runs a setting that names none with, as last known.
    public let defaults: ModelDefaults?
    /// Whether the defaults are those the machine told last.
    public let defaultsAreCurrent: Bool
    /// The effort the agent of a session that names none runs with, as last known.
    public let runningEffort: String?
    /// The context window the agent of a session reported at the end of its last turn, in tokens.
    public let reportedWindow: Int64?
    /// The models of the picker.
    public let rows: [ModelRow]

    public init(
        setting: ModelSetting, models: [ModelChoice], defaults: ModelDefaults?, defaultsAreCurrent: Bool = true,
        runningEffort: String? = nil, reportedWindow: Int64? = nil
    ) {
        self.setting = setting
        self.defaults = defaults.flatMap { $0.model.isEmpty ? nil : $0 }
        self.defaultsAreCurrent = defaultsAreCurrent
        self.runningEffort = runningEffort.flatMap { $0.isEmpty ? nil : $0 }
        self.reportedWindow = reportedWindow.flatMap { $0 > 0 ? $0 : nil }
        rows = ModelRow.rows(models, keeping: setting.model.isEmpty ? self.defaults?.model : setting.model)
    }

    // MARK: - What the setting runs

    /// The model the setting runs: the one it names, else the one the config of Claude Code
    /// resolves to; nil while unknown.
    public var shownModel: String? {
        setting.model.isEmpty ? defaults?.model : setting.model
    }

    /// The effort the setting runs with: the one it names, else the one its agent says it runs
    /// with, else the default effort of the machine when the model is the one the config runs; nil
    /// while unknown, as for another model no agent runs yet.
    public var shownEffort: String? {
        if !setting.effort.isEmpty { return setting.effort }
        return configEffort
    }

    /// The row of the model the setting runs.
    var shownRow: ModelRow? {
        shownModel.flatMap { ModelRow.row(for: $0, in: rows) }
    }

    /// The row of the model the config of Claude Code runs.
    var configRow: ModelRow? {
        defaults.flatMap { ModelRow.row(for: $0.model, in: rows) }
    }

    /// The effort the config of Claude Code gives the model shown: the one its agent runs with when
    /// the setting names none, else the default one when the model shown is that of the config.
    var configEffort: String? {
        if setting.effort.isEmpty, let runningEffort { return runningEffort }
        guard let shownRow, shownRow == configRow, let effort = defaults?.effort, !effort.isEmpty else { return nil }
        return effort
    }

    // MARK: - What the picker shows

    /// What the button of the picker shows: "Opus 5.5 · 1M · High", the window as the agent
    /// reported it, in grey while it comes from defaults the machine no longer confirms; a
    /// placeholder while the model is not known.
    public var summary: ChipLabel {
        guard let shownModel else { return .known(nil) }
        var parts = [shownRow?.choice.name ?? ModelNaming.choice(for: shownModel).name]
        if let reportedWindow { parts.append(ContextWindow.title(of: reportedWindow)) }
        if let shownEffort { parts.append(Self.title(ofEffort: shownEffort)) }
        let text = parts.joined(separator: ModelPickerContent.separator)
        return setting.model.isEmpty && !defaultsAreCurrent ? .tentative(text) : .known(text)
    }

    /// The content of the picker: the models by provider and the efforts of the model shown, each
    /// value the config of Claude Code resolves to tagged.
    public var content: ModelPickerContent {
        let shownRow = shownRow
        let configRow = configRow
        let tag = String(localized: "config", bundle: #bundle)
        let crowded = Dictionary(grouping: rows) { [$0.choice.provider, $0.choice.family] }
            .filter { $0.value.count > 1 }
        let models = rows.map { row in
            MenuOption(
                row.id, title: row.choice.name, subtitle: row == configRow ? tag : nil, section: row.choice.provider,
                group: crowded[[row.choice.provider, row.choice.family]] == nil ? nil : row.choice.family)
        }
        let effort = shownEffort
        let configEffort = configEffort
        let efforts = Self.offered(levels: shownRow?.choice.efforts, current: effort ?? "").map {
            MenuOption($0.rawValue, title: $0.title, subtitle: $0.rawValue == configEffort ? tag : nil)
        }
        return ModelPickerContent(
            summary: summary, models: models, model: shownRow?.id, heading: shownRow?.choice.name, efforts: efforts,
            effort: effort, follows: setting.followsConfig,
            canSwitchFollow: !setting.followsConfig || (shownModel != nil && defaultsAreCurrent), titles: Self.titles)
    }

    /// The texts of the picker.
    static var titles: ModelPickerContent.Titles {
        ModelPickerContent.Titles(
            search: String(localized: "Search", bundle: #bundle), models: String(localized: "Models", bundle: #bundle),
            options: String(localized: "Options of the model", bundle: #bundle),
            efforts: String(localized: "Effort", bundle: #bundle),
            follow: String(localized: "Follow Claude Code config", bundle: #bundle))
    }

    /// The efforts a picker offers: those levels names, and current; every effort while levels are
    /// unknown.
    static func offered(levels: [String]?, current: String) -> [Kit.Effort] {
        Kit.Effort.allCases.filter { effort in
            guard let levels, !levels.isEmpty else { return true }
            return levels.contains(effort.rawValue) || effort.rawValue == current
        }
    }

    /// The label of an effort.
    static func title(ofEffort effort: String) -> String {
        Kit.Effort(rawValue: effort)?.title ?? effort
    }

    // MARK: - What a choice names

    /// The setting a choice of the picker leaves. Any value picked stops following the config of
    /// Claude Code for what it names, and following it again names nothing.
    public func applying(_ choice: ModelPickerChoice) -> ModelSetting {
        var next = setting
        switch choice {
        case .model(let id):
            guard let row = rows.first(where: { $0.id == id }) else { return next }
            // The model the setting names already: picking it again changes nothing.
            if !setting.model.isEmpty, row == shownRow { return next }
            next.model = name(of: row)
        case .effort(let effort):
            next.effort = effort
        case .follow(true):
            next = ModelSetting()
        case .follow(false):
            // Only what the machine confirms is named: a default kept from an earlier answer may
            // no longer be the one its config runs.
            guard setting.followsConfig, defaultsAreCurrent, let shownModel else { return next }
            next.model = shownRow.map(name(of:)) ?? shownModel
        }
        return next
    }

    /// The name the picker gives the model of row: the model of the config keeps the window its
    /// config asks for, so that naming it runs the same model.
    private func name(of row: ModelRow) -> String {
        guard row == configRow, let defaults, ContextWindow.suffix(of: row.id).isEmpty else { return row.id }
        return row.id + ContextWindow.suffix(of: defaults.model)
    }
}
