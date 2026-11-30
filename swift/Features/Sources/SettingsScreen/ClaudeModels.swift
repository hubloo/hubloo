import FeatureCore
import Foundation
import Kit
import Observation

/// EnvironmentRow is an environment variable as the user edits it.
public struct EnvironmentRow: Identifiable, Equatable, Sendable {
    /// id keeps a row while its name is edited.
    public let id: UUID
    /// name is the name of the variable.
    public var name: String
    /// value is its value, kept among the secrets since it may be a key.
    public var value: String

    /// EnvironmentRow is the variable name of the given value.
    public init(id: UUID = UUID(), name: String, value: String) {
        self.id = id
        self.name = name
        self.value = value
    }
}

/// ClaudeSecretsModel edits the settings of Claude that live among the secrets rather than in the
/// synced settings, since they may hold keys: the API key, the values of the environment variables and
/// the settings.json of Claude Code. It never logs them.
///
/// It writes nothing until a load has succeeded, and nothing that did not change: a write made from
/// what it has not read would erase the secrets of every device.
@MainActor @Observable
public final class ClaudeSecretsModel {
    /// apiKey is the API key as the user edits it.
    public var apiKey = ""
    /// variables are the environment variables, in order.
    public var variables: [EnvironmentRow] = []
    /// settingsJSON is the stored settings.json.
    public private(set) var settingsJSON = ""
    /// failed tells whether the last read or write of the secrets failed.
    public private(set) var failed = false
    /// isLoaded tells whether the secrets have been read; until then nothing is written.
    public private(set) var isLoaded = false

    @ObservationIgnored private let secrets: any SecretStore
    @ObservationIgnored private var storedAPIKey = ""
    @ObservationIgnored private var storedNames: [String] = []
    @ObservationIgnored private var storedValues: [String: String] = [:]

    /// ClaudeSecretsModel reads and writes the secrets in secrets.
    public init(secrets: any SecretStore) {
        self.secrets = secrets
    }

    /// load reads the secrets, the variables in the order of names.
    public func load(names: [String]) async {
        do {
            storedAPIKey = try await secrets.secret(.anthropicAPIKey) ?? ""
            apiKey = storedAPIKey
            let values = try await secrets.environment()
            variables = names.map { EnvironmentRow(name: $0, value: values[$0] ?? "") }
            (storedNames, storedValues) = EnvironmentEditing.normalized(variables)
            settingsJSON = try await secrets.secret(.claudeSettingsJSON) ?? ""
            failed = false
            isLoaded = true
        } catch {
            failed = true
        }
    }

    /// saveAPIKey stores the key when it changed; an empty key removes it.
    public func saveAPIKey() async {
        let value = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isLoaded, value != storedAPIKey else { return }
        await attempt {
            try await secrets.setSecret(value.isEmpty ? nil : value, for: .anthropicAPIKey)
            storedAPIKey = value
        }
    }

    /// addVariable adds an empty variable at the end, for the user to fill.
    public func addVariable() {
        variables.append(EnvironmentRow(name: "", value: ""))
    }

    /// removeVariable removes the variable id; saveEnvironment stores the change.
    public func removeVariable(_ id: UUID) {
        variables.removeAll { $0.id == id }
    }

    /// saveEnvironment stores the names of the variables in settings and their values among the
    /// secrets, when they changed since the load.
    public func saveEnvironment(in settings: SettingsModel) async {
        let (names, values) = EnvironmentEditing.normalized(variables)
        guard isLoaded, names != storedNames || values != storedValues else { return }
        await attempt {
            try await secrets.setEnvironment(values)
            try settings.update { $0.claude.environmentNames = names }
            storedNames = names
            storedValues = values
        }
    }

    /// saveSettingsJSON stores text when it is a JSON object or empty, and tells whether it did.
    @discardableResult
    public func saveSettingsJSON(_ text: String) async -> Bool {
        guard isLoaded, SettingsJSON.isValid(text) else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        await attempt {
            try await secrets.setSecret(trimmed.isEmpty ? nil : text, for: .claudeSettingsJSON)
            settingsJSON = trimmed.isEmpty ? "" : text
        }
        return !failed
    }

    private func attempt(_ write: () async throws -> Void) async {
        do {
            try await write()
            failed = false
        } catch {
            failed = true
        }
    }
}

/// SettingsJSON checks the settings.json the user writes by hand before it is sent to every session.
public enum SettingsJSON {
    /// isValid tells whether text is empty or a JSON object, the only shapes Claude Code reads.
    public static func isValid(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) is [String: Any]
    }
}

/// EnvironmentEditing turns the rows the user edits into what the settings and the secrets store.
public enum EnvironmentEditing {
    /// normalized returns the names of rows in order and their values by name. A row without a name
    /// is left out; of two rows of the same name, the first gives the place and the last the value,
    /// as the environment of a session would read them.
    public static func normalized(_ rows: [EnvironmentRow]) -> (names: [String], values: [String: String]) {
        var names: [String] = []
        var values: [String: String] = [:]
        for row in rows {
            let name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            if values[name] == nil { names.append(name) }
            values[name] = row.value
        }
        return (names, values)
    }
}
