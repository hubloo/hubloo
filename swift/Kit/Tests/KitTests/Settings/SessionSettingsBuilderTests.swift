import Testing

@testable import Kit

private typealias Variable = SessionSettingsBuilder.Variable
private typealias Credential = SessionSettingsBuilder.Credential

@Suite struct SessionSettingsBuilderTests {
    @Test func buildsTheDefaults() {
        let snapshot = SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets()).message
        #expect(snapshot.model.isEmpty)
        #expect(snapshot.effort.isEmpty)
        #expect(snapshot.permissionMode == "auto")
        #expect(snapshot.archiveOnMerge)
        #expect(snapshot.env == [Variable.disableAutoMemory: "0"])
        #expect(snapshot.credentials.isEmpty)
        #expect(snapshot.claudeSettingsJson.isEmpty)
    }

    @Test func leavesTheWorksiteToTheProviders() {
        let snapshot = SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets())
        #expect(!snapshot.message.hasWorksite)
        #expect(snapshot.worksite == nil)
    }

    @Test func carriesTheWorksiteChosen() {
        let snapshot = SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets())

        let inFolder = snapshot.choosing(worksite: "")
        let inColony = snapshot.choosing(worksite: "colony")
        let undecided = inColony.choosing(worksite: nil)

        #expect(inFolder.message.hasWorksite)
        #expect(inFolder.worksite == "")
        #expect(inColony.worksite == "colony")
        #expect(!undecided.message.hasWorksite)
        #expect(inColony.model == snapshot.model, "the other settings stay")
    }

    @Test func copiesTheSessionDefaults() {
        var settings = AppSettings()
        settings.sessions.model = " claude-opus-5-5 "
        settings.sessions.effort = .xhigh
        settings.sessions.permissionMode = .acceptEdits
        settings.sessions.archiveOnMerge = false
        let snapshot = SessionSettingsBuilder.build(from: settings, secrets: SessionSecrets())
        #expect(snapshot.model == "claude-opus-5-5")
        #expect(snapshot.effort == "xhigh")
        #expect(snapshot.permissionMode == "acceptEdits")
        #expect(!snapshot.archiveOnMerge)
    }

    @Test func sendsTheVariablesTheBaseURLAndTheKey() {
        var settings = AppSettings()
        settings.claude.baseURL = "https://proxy.example "
        settings.claude.environmentNames = ["CLAUDE_CODE_NO_FLICKER"]
        let snapshot = SessionSettingsBuilder.build(
            from: settings,
            secrets: SessionSecrets(anthropicAPIKey: "sk-ant-1", environment: ["CLAUDE_CODE_NO_FLICKER": "1"])
        ).message
        #expect(
            snapshot.env == [
                "CLAUDE_CODE_NO_FLICKER": "1",
                Variable.disableAutoMemory: "0",
                Variable.baseURL: "https://proxy.example",
                Variable.apiKey: "sk-ant-1",
            ])
    }

    @Test func keepsTheGitHubTokenAwayFromTheAgent() {
        let snapshot = SessionSettingsBuilder.build(
            from: AppSettings(), secrets: SessionSecrets(gitHubToken: " ghu_1 ")
        ).message
        #expect(snapshot.credentials == [Credential.gitHub: "ghu_1"])
        #expect(!snapshot.env.values.contains("ghu_1"))
    }

    @Test func sendsTheSettingsOfClaudeCode() {
        let json = #"{"includeCoAuthoredBy": false}"#
        let snapshot = SessionSettingsBuilder.build(
            from: AppSettings(), secrets: SessionSecrets(claudeSettingsJSON: json + "\n"))
        #expect(snapshot.message.claudeSettingsJson == json)
        #expect(snapshot.hasClaudeSettings)
    }

    @Test func sendsTheVariablesWithAValueOnly() {
        var settings = AppSettings()
        settings.claude.environmentNames = ["A", "B", "  ", "C"]
        let snapshot = SessionSettingsBuilder.build(
            from: settings,
            secrets: SessionSecrets(environment: ["A": "1", "  ": "skipped", "C": " kept as written ", "D": "unused"])
        ).message
        #expect(snapshot.env == ["A": "1", "C": " kept as written ", Variable.disableAutoMemory: "0"])
    }

    @Test func letsTheFieldsWinOverTheVariables() {
        var settings = AppSettings()
        settings.claude.baseURL = "https://field.example"
        settings.claude.code.autoMemory = false
        let names = [Variable.baseURL, Variable.apiKey, Variable.disableAutoMemory]
        settings.claude.environmentNames = names
        let snapshot = SessionSettingsBuilder.build(
            from: settings,
            secrets: SessionSecrets(
                anthropicAPIKey: "sk-ant-field",
                environment: Dictionary(uniqueKeysWithValues: names.map { ($0, "var") }))
        ).message
        #expect(snapshot.env[Variable.baseURL] == "https://field.example")
        #expect(snapshot.env[Variable.apiKey] == "sk-ant-field")
        #expect(snapshot.env[Variable.disableAutoMemory] == "1")
    }

    @Test func keepsTheVariablesWhenTheFieldsAreEmpty() {
        var settings = AppSettings()
        settings.claude.baseURL = "  "
        settings.claude.environmentNames = [Variable.baseURL, Variable.apiKey]
        let snapshot = SessionSettingsBuilder.build(
            from: settings,
            secrets: SessionSecrets(
                anthropicAPIKey: " ",
                environment: [Variable.baseURL: "https://variable.example", Variable.apiKey: "sk-ant-variable"])
        ).message
        #expect(snapshot.env[Variable.baseURL] == "https://variable.example")
        #expect(snapshot.env[Variable.apiKey] == "sk-ant-variable")
    }

    @Test func readsTheSecretsOfTheStore() async throws {
        let secrets = InMemorySecretStore([
            .anthropicAPIKey: "sk-ant-store", .gitHubToken: "ghu_store", .claudeSettingsJSON: "{}",
        ])
        try await secrets.setEnvironment(["A": "1"])
        var settings = AppSettings()
        settings.claude.environmentNames = ["A"]
        let snapshot = try await SessionSettingsBuilder(secrets: secrets).build(from: settings).message
        #expect(snapshot.env == ["A": "1", Variable.apiKey: "sk-ant-store", Variable.disableAutoMemory: "0"])
        #expect(snapshot.credentials == [Credential.gitHub: "ghu_store"])
        #expect(snapshot.claudeSettingsJson == "{}")
    }

    @Test func hidesTheSecretsInItsDescriptions() {
        var settings = AppSettings()
        settings.claude.environmentNames = ["SECRET_VAR"]
        let secrets = SessionSecrets(
            anthropicAPIKey: "sk-ant-hidden", gitHubToken: "ghu_hidden", environment: ["SECRET_VAR": "var-hidden"],
            claudeSettingsJSON: #"{"apiKeyHelper":"helper-hidden"}"#)
        let snapshot = SessionSettingsBuilder.build(from: settings, secrets: secrets)
        var dumped = ""
        dump(snapshot, to: &dumped)
        var dumpedSecrets = ""
        dump(secrets, to: &dumpedSecrets)
        let texts = [
            snapshot.description, snapshot.debugDescription, String(describing: snapshot), String(reflecting: snapshot),
            dumped, secrets.description, String(reflecting: secrets), dumpedSecrets,
        ]
        for text in texts {
            for hidden in ["sk-ant-hidden", "ghu_hidden", "var-hidden", "helper-hidden"] {
                #expect(!text.contains(hidden))
            }
        }
        #expect(snapshot.description.contains("SECRET_VAR"))
        #expect(snapshot.environmentNames == [Variable.apiKey, Variable.disableAutoMemory, "SECRET_VAR"])
        #expect(snapshot.credentialNames == [Credential.gitHub])
        #expect(snapshot.model.isEmpty && snapshot.effort.isEmpty)
        #expect(snapshot.permissionMode == "auto" && snapshot.archiveOnMerge)
    }
}
