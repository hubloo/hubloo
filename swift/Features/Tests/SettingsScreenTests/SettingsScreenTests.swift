import DesignSystem
import FeatureCore
import Foundation
import Kit
import SwiftUI
import Synchronization
import Testing

@testable import SettingsScreen

private struct FailingSecretStore: SecretStore {
    func secret(_ key: SecretKey) async throws -> String? { throw SecretStoreError.unreadable }
    func setSecret(_ value: String?, for key: SecretKey) async throws { throw SecretStoreError.unreadable }
}

private enum FakeError: Error { case refused }

/// RecordingSecretStore holds secrets in memory and counts the writes; it can refuse every read.
private final class RecordingSecretStore: SecretStore {
    private struct State {
        var secrets: [SecretKey: String]
        var writes = 0
        let failsReads: Bool
    }

    private let state: Mutex<State>

    init(_ secrets: [SecretKey: String] = [:], failsReads: Bool = false) {
        state = Mutex(State(secrets: secrets, failsReads: failsReads))
    }

    var writes: Int { state.withLock { $0.writes } }

    func secret(_ key: SecretKey) async throws -> String? {
        try state.withLock { state in
            if state.failsReads { throw SecretStoreError.unreadable }
            return state.secrets[key]
        }
    }

    func setSecret(_ value: String?, for key: SecretKey) async throws {
        state.withLock { state in
            state.writes += 1
            state.secrets[key] = value
        }
    }
}

private final class FakeConnector: GitHubConnector {
    let code = GitHubDeviceCode(userCode: "ABCD-1234", verificationURI: URL(fileURLWithPath: "/device"))
    private let state = Mutex<(login: String?, disconnected: Bool)>((nil, false))

    init(login: String?) {
        state.withLock { $0.login = login }
    }

    var disconnected: Bool { state.withLock { $0.disconnected } }

    func start() async throws -> GitHubDeviceCode { code }

    func authorize() async throws -> String {
        guard let login = state.withLock({ $0.login }) else { throw FakeError.refused }
        return login
    }

    func disconnect() async throws {
        state.withLock { $0.disconnected = true }
    }
}

@MainActor @Suite struct ClaudeSecretsModelTests {
    @Test func loadsAndSavesTheKeyAmongTheSecrets() async throws {
        let secrets = InMemorySecretStore([.anthropicAPIKey: "sk-old"])
        let model = ClaudeSecretsModel(secrets: secrets)

        await model.load(names: [])
        #expect(model.apiKey == "sk-old")
        model.apiKey = "  sk-new "
        await model.saveAPIKey()

        #expect(try await secrets.secret(.anthropicAPIKey) == "sk-new")
        #expect(!model.failed)
    }

    @Test func removesAnEmptyKey() async throws {
        let secrets = InMemorySecretStore([.anthropicAPIKey: "sk-old"])
        let model = ClaudeSecretsModel(secrets: secrets)
        await model.load(names: [])
        model.apiKey = ""
        await model.saveAPIKey()
        #expect(try await secrets.secret(.anthropicAPIKey) == nil)
    }

    @Test func tellsWhenTheSecretsFail() async {
        let model = ClaudeSecretsModel(secrets: FailingSecretStore())
        await model.load(names: [])
        #expect(model.failed)
        model.apiKey = "sk"
        await model.saveAPIKey()
        #expect(model.failed)
    }

    @Test func keepsTheNamesInTheSettingsAndTheValuesAmongTheSecrets() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setEnvironment(["A": "1"])
        let settings = PreviewFixtures.settingsModel()
        let model = ClaudeSecretsModel(secrets: secrets)

        await model.load(names: ["A", "B"])
        #expect(model.variables.map(\.value) == ["1", ""])
        model.removeVariable(model.variables[1].id)
        model.addVariable()
        model.variables[1].name = "TOKEN"
        model.variables[1].value = "secret"
        await model.saveEnvironment(in: settings)

        #expect(settings.settings.claude.environmentNames == ["A", "TOKEN"])
        #expect(try await secrets.environment() == ["A": "1", "TOKEN": "secret"])
    }

    @Test func writesNothingBeforeTheLoad() async throws {
        let secrets = RecordingSecretStore([.anthropicAPIKey: "sk-1"])
        try? await secrets.setEnvironment(["A": "1"])
        let before = secrets.writes
        let settings = PreviewFixtures.settingsModel()
        let model = ClaudeSecretsModel(secrets: secrets)

        model.apiKey = ""
        await model.saveAPIKey()
        await model.saveEnvironment(in: settings)
        #expect(await model.saveSettingsJSON("{}") == false)

        #expect(secrets.writes == before)
        #expect(try await secrets.environment() == ["A": "1"])
    }

    @Test func writesNothingAfterAFailedLoad() async {
        let secrets = RecordingSecretStore(failsReads: true)
        let settings = PreviewFixtures.settingsModel()
        try? settings.update { $0.claude.environmentNames = ["A"] }
        let model = ClaudeSecretsModel(secrets: secrets)

        await model.load(names: ["A"])
        #expect(model.failed)
        #expect(!model.isLoaded)
        await model.saveAPIKey()
        await model.saveEnvironment(in: settings)

        #expect(secrets.writes == 0)
        #expect(settings.settings.claude.environmentNames == ["A"])
    }

    @Test func writesNothingThatDidNotChange() async throws {
        let secrets = RecordingSecretStore([.anthropicAPIKey: "sk-1"])
        try await secrets.setEnvironment(["A": "1"])
        let before = secrets.writes
        let model = ClaudeSecretsModel(secrets: secrets)

        await model.load(names: ["A"])
        await model.saveAPIKey()
        await model.saveEnvironment(in: PreviewFixtures.settingsModel())

        #expect(secrets.writes == before)
    }

    @Test func savesOnlyAValidSettingsJSON() async throws {
        let secrets = InMemorySecretStore()
        let model = ClaudeSecretsModel(secrets: secrets)
        await model.load(names: [])

        #expect(await model.saveSettingsJSON("[1]") == false)
        #expect(await model.saveSettingsJSON("{\"verbose\": true}"))
        #expect(try await secrets.secret(.claudeSettingsJSON) == "{\"verbose\": true}")
        #expect(await model.saveSettingsJSON("  "))
        #expect(try await secrets.secret(.claudeSettingsJSON) == nil)
        #expect(model.settingsJSON.isEmpty)
    }
}

@Suite struct GitHubDeviceCodeTests {
    @Test func opensOnlyAPageOfGitHub() throws {
        let gitHub = GitHubDeviceCode(
            userCode: "A", verificationURI: try #require(URL(string: "https://github.com/login/device")))
        let other = GitHubDeviceCode(
            userCode: "A", verificationURI: try #require(URL(string: "https://github.example/login/device")))
        #expect(gitHub.opensInBrowser)
        #expect(!other.opensInBrowser)
    }
}

@Suite struct SettingsJSONTests {
    @Test(arguments: [("", true), ("  \n", true), ("{\"a\": 1}", true), ("[1]", false), ("{", false), ("1", false)])
    func acceptsAnObjectOrNothing(text: String, valid: Bool) {
        #expect(SettingsJSON.isValid(text) == valid)
    }
}

@Suite struct EnvironmentEditingTests {
    @Test func leavesOutTheRowsWithoutName() {
        let (names, values) = EnvironmentEditing.normalized([
            EnvironmentRow(name: " A ", value: "1"), EnvironmentRow(name: "", value: "lost"),
            EnvironmentRow(name: "B", value: "2"), EnvironmentRow(name: "A", value: "3"),
        ])
        #expect(names == ["A", "B"])
        #expect(values == ["A": "3", "B": "2"])
    }
}

@MainActor @Suite struct GitHubConnectionModelTests {
    @Test func recordsTheLoginOnceAuthorized() async {
        let settings = PreviewFixtures.settingsModel()
        let model = GitHubConnectionModel(connector: FakeConnector(login: "octocat"))

        await model.connect(in: settings)

        #expect(settings.settings.integrations.gitHubLogin == "octocat")
        #expect(model.phase == .idle)
    }

    @Test func failsWithoutChangingTheSettings() async {
        let settings = PreviewFixtures.settingsModel()
        let model = GitHubConnectionModel(connector: FakeConnector(login: nil))

        await model.connect(in: settings)

        #expect(settings.settings.integrations.gitHubLogin == nil)
        #expect(model.phase == .failed)
    }

    @Test func forgetsTheLoginOnDisconnect() async throws {
        let settings = PreviewFixtures.settingsModel()
        try settings.update { $0.integrations.gitHubLogin = "octocat" }
        let connector = FakeConnector(login: "octocat")
        let model = GitHubConnectionModel(connector: connector)

        await model.disconnect(in: settings)

        #expect(connector.disconnected)
        #expect(settings.settings.integrations.gitHubLogin == nil)
    }
}

@Suite struct GitHubRowContentTests {
    @Test func saysTheBuildIsNotConfiguredWithoutAClientID() {
        #expect(GitHubRowContent(login: nil, phase: nil) == .notConfigured)
        #expect(GitHubRowContent.notConfiguredTitle == "Not set up in this build")
        #expect(GitHubRowContent.notConfiguredDetail.contains("pull requests"))
    }

    @Test func showsALoginOfAnotherDeviceWithoutOfferingToDisconnectIt() {
        #expect(GitHubRowContent(login: "octocat", phase: nil) == .connected(login: "octocat", canDisconnect: false))
    }

    @Test func offersEachStepOfTheDeviceFlowWithAClientID() {
        let code = GitHubDeviceCode(userCode: "ABCD-1234", verificationURI: URL(fileURLWithPath: "/device"))
        #expect(GitHubRowContent(login: "octocat", phase: .idle) == .connected(login: "octocat", canDisconnect: true))
        #expect(GitHubRowContent(login: nil, phase: .idle) == .disconnected)
        #expect(GitHubRowContent(login: nil, phase: .failed) == .disconnected)
        #expect(GitHubRowContent(login: nil, phase: .starting) == .connecting)
        #expect(GitHubRowContent(login: nil, phase: .waiting(code)) == .connecting)
    }
}

@Suite struct MachineListTests {
    private func machine(_ id: String, _ name: String, versions: [String] = ["v1"]) -> Hubloo_V1_Machine {
        .with {
            $0.id = id
            $0.name = name
            $0.apiVersions = versions
        }
    }

    @Test func listsTheAddedMachinesThenTheConnectedOnes() {
        let entries = [MachineEntry(id: "b", name: "Mac mini", transport: .localSocket(path: "/s"))]
        let rows = MachineList.rows(
            entries: entries,
            info: ["b": machine("b", "Mac mini (renommé)"), "c": machine("c", "Zed"), "a": machine("a", "MacBook")])

        #expect(rows.map(\.id) == ["b", "a", "c"])
        #expect(rows[0].name == "Mac mini (renommé)")
        #expect(rows[0].entry != nil)
        #expect(rows[1].entry == nil)
    }

    @Test func flagsAServiceThatDoesNotSpeakTheAPI() {
        let entries = [MachineEntry(id: "far", name: "VPS", transport: .localSocket(path: "/s"))]
        let rows = MachineList.rows(entries: entries, info: ["old": machine("old", "Old", versions: ["v0"])])
        #expect(rows.first { $0.id == "far" }?.isCompatible == true)
        #expect(rows.first { $0.id == "old" }?.isCompatible == false)
    }

    @Test func offersToAddTheConnectedMachines() {
        let missing = MachineList.missingEntries(
            entries: [], info: ["a": machine("a", "MacBook")], socketPath: "/tmp/hubloo.sock")
        #expect(
            missing == [
                MachineEntry(
                    id: "a", name: "MacBook", transport: .localSocket(path: "/tmp/hubloo.sock"), importOffered: true)
            ])
        #expect(
            MachineList.missingEntries(
                entries: missing, info: ["a": machine("a", "MacBook")], socketPath: "/tmp/hubloo.sock"
            ).isEmpty)
    }
}

@MainActor @Suite struct SettingsChoicesTests {
    @Test func thePickerWritesTheModelAndTheEffortOfNewSessions() {
        var sessions = SessionDefaults()
        func pick(_ choice: ModelPickerChoice) {
            let selection = ModelSelection(
                setting: ModelSetting(model: sessions.model, effort: sessions.effort?.rawValue ?? ""),
                models: SettingChoices.models, defaults: ModelDefaults(model: "claude-opus-5-5[1m]", effort: "medium"))
            SessionsSection.apply(selection.applying(choice), to: &sessions)
        }

        pick(.effort("high"))
        #expect(sessions.model.isEmpty, "the model still follows the config of Claude Code")
        #expect(sessions.effort == .high)

        pick(.model("claude-sonnet-5-5"))
        #expect(sessions.model == "claude-sonnet-5-5")
        #expect(sessions.effort == .high, "the effort named stays")
        pick(.model("claude-opus-5-5"))
        #expect(sessions.model == "claude-opus-5-5[1m]", "the model of the config, with its window")

        SessionsSection.apply(
            ModelSelection(setting: ModelSetting(model: "opus", effort: "high"), models: [], defaults: nil).applying(
                .follow(true)), to: &sessions)
        #expect(sessions.model.isEmpty)
        #expect(sessions.effort == nil, "following the config again names nothing")
    }

    @Test func readsTheModeAndTheAppearanceAsOptions() {
        var mode = Kit.PermissionMode.auto
        let modeBinding = SessionsSection.modeID(Binding(get: { mode }, set: { mode = $0 }))
        modeBinding.wrappedValue = "plan"
        modeBinding.wrappedValue = "unknown"
        #expect(mode == .plan)

        var theme = Appearance.Theme.auto
        AppearanceChoices.id(Binding(get: { theme }, set: { theme = $0 })).wrappedValue = "dark"
        #expect(theme == .dark)
        #expect(AppearanceChoices.themes.map(\.title) == ["Light", "Dark", "Auto"])
    }

    @Test func everySectionHasATitleAndASymbol() {
        #expect(
            SettingsSectionID.allCases.map(\.title) == [
                "Profile", "Claude", "Sessions", "Integrations", "Machines", "Appearance", "Shortcuts",
            ])
        #expect(!SettingsSectionID.shortcuts.isSynced)
    }
}
