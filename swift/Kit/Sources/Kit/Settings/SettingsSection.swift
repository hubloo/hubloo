import Foundation
import OSLog

/// SettingsSection is a part of AppSettings stored under its own key: one JSON blob per section keeps
/// each value small, and lets two devices change two sections at once without overwriting each other.
public enum SettingsSection: String, Sendable, CaseIterable {
    case profile, claude, sessions, appearance, machines, order, integrations, folders

    /// key is the key of the section in the key-value store.
    public var key: String { "hubloo.settings.\(rawValue)" }

    /// maximumSize is the largest blob a section may take, in bytes. iCloud keeps 1 MB per app, and
    /// every section at its largest still fits in it.
    public static let maximumSize = 120 * 1024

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
        case .machines: try encodeMachines(of: settings)
        case .order: try encode(settings.order)
        case .integrations: try encode(settings.integrations)
        case .folders: try encode(settings.folders)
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
        case .machines: try decodeMachines(data, into: &settings)
        case .order: settings.order = try decode(data, section: section, defaults: ManualOrder())
        case .integrations: settings.integrations = try decode(data, section: section, defaults: Integrations())
        case .folders: settings.folders = try decode(data, section: section, defaults: FolderList())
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
        case .machines:
            settings.machines = defaults.machines
            settings.unreadableMachines = defaults.unreadableMachines
        case .order: settings.order = defaults.order
        case .integrations: settings.integrations = defaults.integrations
        case .folders: settings.folders = defaults.folders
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

    private static let logger = Logger(subsystem: "com.hubloo.kit", category: "settings")

    private static func encode<Value: Encodable>(_ value: Value) throws -> Data {
        try envelope(object(of: value))
    }

    private static func object<Value: Encodable>(of value: Value) throws -> Any {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try JSONSerialization.jsonObject(with: encoder.encode(value), options: .fragmentsAllowed)
    }

    private static func envelope(_ object: Any) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: ["version": AppSettings.schemaVersion, "value": object], options: .sortedKeys)
    }

    /// encodeMachines writes the machines this app reads, and puts back those it cannot, as they were,
    /// at their place in the list, or at its end when the list got shorter.
    private static func encodeMachines(of settings: AppSettings) throws -> Data {
        var entries = try object(of: settings.machines) as? [Any] ?? []
        for machine in settings.unreadableMachines.sorted(by: { $0.position < $1.position }) {
            guard
                let entry = try? JSONSerialization.jsonObject(
                    with: Data(machine.json.utf8), options: .fragmentsAllowed)
            else { continue }
            entries.insert(entry, at: min(max(machine.position, 0), entries.count))
        }
        return try envelope(entries)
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

    /// decodeMachines reads the machines one by one. It keeps those it cannot read, such as a machine
    /// a newer app reaches through a transport this one does not know, as JSON to write back.
    private static func decodeMachines(_ data: Data, into settings: inout AppSettings) throws {
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let stored = envelope["value"]
        else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "no settings envelope")) }
        let version = envelope["version"] as? Int ?? 1
        guard let entries = migrated(stored, of: .machines, from: version) as? [Any] else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "machines are not a list"))
        }
        var machines: [MachineEntry] = []
        var unreadable: [UnreadableMachine] = []
        for (position, entry) in entries.enumerated() {
            guard
                let json = try? JSONSerialization.data(
                    withJSONObject: entry, options: [.fragmentsAllowed, .sortedKeys])
            else { continue }
            if let machine = try? JSONDecoder().decode(MachineEntry.self, from: json) {
                machines.append(machine)
            } else if let raw = String(bytes: json, encoding: .utf8) {
                unreadable.append(UnreadableMachine(position: position, json: raw))
            }
        }
        if !unreadable.isEmpty {
            logger.notice("kept \(unreadable.count, privacy: .public) machines this version cannot read")
        }
        settings.machines = machines
        settings.unreadableMachines = unreadable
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
