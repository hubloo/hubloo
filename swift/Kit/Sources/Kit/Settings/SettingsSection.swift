import Foundation

/// SettingsSection is a part of AppSettings stored under its own key: one JSON blob per section keeps
/// each value small, and lets two devices change two sections at once without overwriting each other.
public enum SettingsSection: String, Sendable, CaseIterable {
    case profile, claude, sessions, appearance, machines, order, integrations

    /// key is the key of the section in the key-value store.
    public var key: String { "hubloo.settings.\(rawValue)" }

    /// maximumSize is the largest blob a section may take, in bytes. iCloud keeps 1 MB per app, and
    /// every section at its largest still fits in it.
    public static let maximumSize = 128 * 1024

    init?(key: String) {
        guard let section = Self.allCases.first(where: { $0.key == key }) else { return nil }
        self = section
    }
}

/// SettingsError is an error of the settings.
public enum SettingsError: Error, Equatable {
    /// sectionTooLarge says a section would not fit in the key-value store.
    case sectionTooLarge(SettingsSection, bytes: Int)
    /// newerSchema says a newer app wrote the section; writing it would lose what this one cannot read.
    case newerSchema(SettingsSection, version: Int)
}

/// SettingsCodec turns the sections of AppSettings into the blobs of the key-value store and back.
///
/// A blob is an envelope `{"version": n, "value": …}`. Reading migrates a value written by an older
/// schema, then lays it over the defaults, so a field it lacks keeps its default and a field it does
/// not know (written by a newer app) is ignored.
enum SettingsCodec {
    static func encode(_ section: SettingsSection, of settings: AppSettings) throws -> Data {
        switch section {
        case .profile: try encode(settings.profile)
        case .claude: try encode(settings.claude)
        case .sessions: try encode(settings.sessions)
        case .appearance: try encode(settings.appearance)
        case .machines: try encode(settings.machines)
        case .order: try encode(settings.order)
        case .integrations: try encode(settings.integrations)
        }
    }

    /// decode reads the blob of section into settings, and leaves settings as it is when the blob cannot
    /// be read.
    static func decode(_ section: SettingsSection, from data: Data, into settings: inout AppSettings) throws {
        switch section {
        case .profile: settings.profile = try decode(data, section: section, defaults: Profile())
        case .claude: settings.claude = try decode(data, section: section, defaults: ClaudeSettings())
        case .sessions: settings.sessions = try decode(data, section: section, defaults: SessionDefaults())
        case .appearance: settings.appearance = try decode(data, section: section, defaults: Appearance())
        case .machines: settings.machines = try decode(data, section: section, defaults: [MachineEntry]())
        case .order: settings.order = try decode(data, section: section, defaults: ManualOrder())
        case .integrations: settings.integrations = try decode(data, section: section, defaults: Integrations())
        }
    }

    /// reset puts section of settings back to its defaults.
    static func reset(_ section: SettingsSection, in settings: inout AppSettings) {
        let defaults = AppSettings()
        switch section {
        case .profile: settings.profile = defaults.profile
        case .claude: settings.claude = defaults.claude
        case .sessions: settings.sessions = defaults.sessions
        case .appearance: settings.appearance = defaults.appearance
        case .machines: settings.machines = defaults.machines
        case .order: settings.order = defaults.order
        case .integrations: settings.integrations = defaults.integrations
        }
    }

    /// version returns the schema version a blob was written with, nil when it is not an envelope.
    static func version(of data: Data) -> Int? {
        guard let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return envelope["version"] as? Int
    }

    /// migrated brings value, written by schema version, to AppSettings.schemaVersion one step at a time.
    static func migrated(_ value: Any, of section: SettingsSection, from version: Int) -> Any {
        var value = value
        for step in stride(from: version, to: AppSettings.schemaVersion, by: 1) {
            value = migrationStep(value, of: section, from: step)
        }
        return value
    }

    /// migrationStep brings value of section from schema version to version + 1. Each new schema
    /// version adds its case here.
    private static func migrationStep(_ value: Any, of section: SettingsSection, from version: Int) -> Any {
        value
    }

    private static func encode<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let object = try JSONSerialization.jsonObject(with: encoder.encode(value), options: .fragmentsAllowed)
        return try JSONSerialization.data(
            withJSONObject: ["version": AppSettings.schemaVersion, "value": object], options: .sortedKeys)
    }

    private static func decode<Value: Codable>(_ data: Data, section: SettingsSection, defaults: Value) throws
        -> Value
    {
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let stored = envelope["value"]
        else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "no settings envelope")) }
        let version = envelope["version"] as? Int ?? 1
        let base = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(defaults), options: .fragmentsAllowed)
        let merged = overlay(migrated(stored, of: section, from: version), on: base)
        return try JSONDecoder().decode(
            Value.self, from: JSONSerialization.data(withJSONObject: merged, options: .fragmentsAllowed))
    }

    /// overlay lays value over base: objects merge key by key, anything else replaces base.
    static func overlay(_ value: Any, on base: Any) -> Any {
        guard let value = value as? [String: Any], var base = base as? [String: Any] else { return value }
        for (key, item) in value {
            base[key] = base[key].map { overlay(item, on: $0) } ?? item
        }
        return base
    }
}
