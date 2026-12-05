import Foundation

/// SessionSecrets are the secrets a session receives. Its description never shows them.
public struct SessionSecrets: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public var anthropicAPIKey: String?
    public var gitHubToken: String?
    /// environment holds the values of the environment variables, by name.
    public var environment: [String: String]
    public var claudeSettingsJSON: String?

    public init(
        anthropicAPIKey: String? = nil, gitHubToken: String? = nil, environment: [String: String] = [:],
        claudeSettingsJSON: String? = nil
    ) {
        self.anthropicAPIKey = anthropicAPIKey
        self.gitHubToken = gitHubToken
        self.environment = environment
        self.claudeSettingsJSON = claudeSettingsJSON
    }

    public var description: String { "SessionSecrets(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// SessionSnapshot is the snapshot of the settings the app sends when it creates a session. It holds
/// keys and tokens, so its description, debug description and mirror show only their names; the
/// transport alone reads the message it wraps.
public struct SessionSnapshot: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    /// message is what the transport sends.
    let message: Hubloo_V1_SessionSettings

    init(_ message: Hubloo_V1_SessionSettings) {
        self.message = message
    }

    public var model: String { message.model }
    public var effort: String { message.effort }
    public var permissionMode: String { message.permissionMode }
    public var archiveOnMerge: Bool { message.archiveOnMerge }
    /// environmentNames are the names of the variables of the environment of the agent, sorted.
    public var environmentNames: [String] { message.env.keys.sorted() }
    /// credentialNames are the connectors the service receives a token for, sorted.
    public var credentialNames: [String] { message.credentials.keys.sorted() }
    /// hasClaudeSettings tells whether a settings.json of Claude Code goes with the session.
    public var hasClaudeSettings: Bool { !message.claudeSettingsJson.isEmpty }
    /// worksite is where the user chose for the agent to work: the provider of a worksite, empty for
    /// the folder itself; nil leaves it to the providers of the machine.
    public var worksite: String? { message.hasWorksite ? message.worksite : nil }

    /// choosing returns the snapshot with worksite as where the user chose for the agent to work;
    /// nil leaves it to the providers of the machine.
    public func choosing(worksite: String?) -> SessionSnapshot {
        var chosen = message
        if let worksite {
            chosen.worksite = worksite
        } else {
            chosen.clearWorksite()
        }
        return SessionSnapshot(chosen)
    }

    public var description: String {
        "SessionSnapshot(model: \(model), effort: \(effort), permissionMode: \(permissionMode), "
            + "archiveOnMerge: \(archiveOnMerge), env: \(redacted(environmentNames)), "
            + "credentials: \(redacted(credentialNames)), claudeSettings: \(hasClaudeSettings ? "<redacted>" : "-"))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "model": model, "effort": effort, "permissionMode": permissionMode, "archiveOnMerge": archiveOnMerge,
                "env": redacted(environmentNames), "credentials": redacted(credentialNames),
                "hasClaudeSettings": hasClaudeSettings,
            ], displayStyle: .struct)
    }

    private func redacted(_ names: [String]) -> String {
        "[" + names.map { "\($0): <redacted>" }.joined(separator: ", ") + "]"
    }
}

/// SessionSettingsBuilder builds the snapshot of the settings the app sends when it creates a session.
///
/// The environment of the agent is built in two layers, the second replacing the variables of the
/// first:
///
/// 1. the environment variables of the user, in their order, each with its value from the secrets;
///    a name without a value, or empty once trimmed, is skipped;
/// 2. the fields: `CLAUDE_CODE_DISABLE_AUTO_MEMORY` (`1` when automatic memory is off, `0` when it
///    is on), `ANTHROPIC_BASE_URL` from the base URL when it is set, and `ANTHROPIC_API_KEY` from
///    the secrets when it is set.
///
/// A field wins over a variable of the same name, since the field is where the user sets it on
/// purpose; an empty field leaves the variable as it is. Fields, secrets and names are trimmed of
/// whitespace at both ends and count as unset when empty; the value of a variable is sent as written.
///
/// The GitHub token never reaches the agent: it goes in the credentials, under `github`, for the
/// connectors of the service.
public struct SessionSettingsBuilder: Sendable {
    /// Variable names the variables the builder writes.
    public enum Variable {
        public static let disableAutoMemory = "CLAUDE_CODE_DISABLE_AUTO_MEMORY"
        public static let baseURL = "ANTHROPIC_BASE_URL"
        public static let apiKey = "ANTHROPIC_API_KEY"
    }

    /// Credential names the credentials the builder writes.
    public enum Credential {
        public static let gitHub = "github"
    }

    public let secrets: any SecretStore

    public init(secrets: any SecretStore) {
        self.secrets = secrets
    }

    /// build reads the secrets and builds the snapshot of settings.
    public func build(from settings: AppSettings) async throws -> SessionSnapshot {
        let values = SessionSecrets(
            anthropicAPIKey: try await secrets.secret(.anthropicAPIKey),
            gitHubToken: try await secrets.secret(.gitHubToken),
            environment: try await secrets.environment(),
            claudeSettingsJSON: try await secrets.secret(.claudeSettingsJSON))
        return Self.build(from: settings, secrets: values)
    }

    /// build builds the snapshot of settings with secrets.
    public static func build(from settings: AppSettings, secrets: SessionSecrets) -> SessionSnapshot {
        var message = Hubloo_V1_SessionSettings()
        message.model = trimmed(settings.sessions.model) ?? ""
        message.effort = settings.sessions.effort?.rawValue ?? ""
        message.permissionMode = settings.sessions.permissionMode.rawValue
        message.archiveOnMerge = settings.sessions.archiveOnMerge
        message.claudeSettingsJson = trimmed(secrets.claudeSettingsJSON) ?? ""

        var env: [String: String] = [:]
        for name in settings.claude.environmentNames {
            guard let value = secrets.environment[name], let name = trimmed(name) else { continue }
            env[name] = value
        }
        env[Variable.disableAutoMemory] = settings.claude.code.autoMemory ? "0" : "1"
        if let baseURL = trimmed(settings.claude.baseURL) { env[Variable.baseURL] = baseURL }
        if let apiKey = trimmed(secrets.anthropicAPIKey) { env[Variable.apiKey] = apiKey }
        message.env = env

        if let token = trimmed(secrets.gitHubToken) { message.credentials[Credential.gitHub] = token }
        return SessionSnapshot(message)
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}
