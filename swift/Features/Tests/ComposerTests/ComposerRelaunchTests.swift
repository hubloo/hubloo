import Composer
import FeatureCore
import FeatureTesting
import Kit
import Testing

@MainActor
@Suite struct ComposerRelaunchTests {
    private func model(_ session: Hubloo_V1_Session) -> (ComposerModel, RecordingCommands) {
        let commands = RecordingCommands()
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(session), commands: commands)
        return (model, commands)
    }

    @Test func relaunchesAnImportedSessionWithTheSettingsOfTheApp() async {
        var imported = Sessions.session()
        imported.imported = true
        imported.clearSettings()
        let (model, commands) = model(imported)
        var built = 0
        var relaunched: [String] = []
        model.relaunch = Relaunch(
            settings: {
                built += 1
                return SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets())
            },
            relaunched: { relaunched.append($0) })

        model.text = "on reprend"
        await model.submit()

        #expect(commands.commands == [.send("on reprend", now: false)])
        #expect(commands.carriedSettings == [true])
        #expect(built == 1)
        #expect(relaunched == [Sessions.id])
    }

    @Test func sendsASessionWithSettingsItsMessageAlone() async {
        let (model, commands) = model(Sessions.session())
        var relaunched: [String] = []
        model.relaunch = Relaunch(
            settings: { SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets()) },
            relaunched: { relaunched.append($0) })

        model.text = "suite"
        await model.submit()

        #expect(commands.carriedSettings == [false])
        #expect(relaunched.isEmpty)
    }

    @Test func keepsTheMessageWhenTheSettingsCannotBeBuilt() async {
        var imported = Sessions.session()
        imported.imported = true
        imported.clearSettings()
        let (model, commands) = model(imported)
        var relaunched: [String] = []
        model.relaunch = Relaunch(
            settings: { throw SecretStoreError.unreadable }, relaunched: { relaunched.append($0) })

        model.text = "on reprend"
        await model.submit()

        #expect(commands.commands.isEmpty)
        #expect(model.text == "on reprend")
        #expect(relaunched.isEmpty)
    }

    /// opensBeforeTheSessionComes opens the chat of an imported session the store does not hold yet,
    /// then brings the session from the machine machineID, the settings reaching turing through the
    /// network; it sends a message and returns what went, and how many snapshots were built.
    private func opensBeforeTheSessionComes(from machineID: String) async throws -> (RecordingCommands, Int) {
        let store = Store()
        let settings = PreviewFixtures.settingsModel()
        try settings.update {
            $0.machines = [
                MachineEntry(
                    id: "turing", name: "Turing",
                    transport: .network(
                        NetworkMachine(address: "https://turing:7443", mode: .mtls, serverKeyID: "k", userID: "u")))
            ]
        }
        let connections = MachineConnections(store: store, settings: settings)
        let commands = RecordingCommands()
        let model = ComposerModel(sessionID: Sessions.id, store: store, commands: commands)
        var built = 0
        model.relaunch = Relaunch(
            allowed: { connections.canRelaunch(Sessions.id) },
            settings: {
                built += 1
                return SessionSettingsBuilder.build(
                    from: AppSettings(), secrets: SessionSecrets(anthropicAPIKey: "sk-ant-secret"))
            },
            relaunched: { _ in })

        // The session arrives after the chat opened, as one read from a hit of the search.
        var imported = Sessions.session()
        imported.imported = true
        imported.clearSettings()
        imported.machineID = machineID
        let transport = FakeTransport()
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = [imported] })
        await store.connect(
            machine: machineID, client: ServiceClient(transport: transport), transport: ScriptedStreamTransport())
        await eventually("the session to come") { store.machine(of: Sessions.id) == machineID }

        model.text = "on reprend"
        await model.submit()
        await store.disconnect(machine: machineID)
        return (commands, built)
    }

    @Test func relaunchesWithoutTheSecretsASessionComingFromTheNetworkAfterTheChatOpened() async throws {
        let (commands, built) = try await opensBeforeTheSessionComes(from: "turing")

        #expect(commands.commands == [.send("on reprend", now: false)])
        #expect(commands.carriedSettings == [false], "no settings, and so no secret, leave for it")
        #expect(built == 0)
    }

    @Test func relaunchesWithTheSecretsASessionComingFromThisMacAfterTheChatOpened() async throws {
        let (commands, built) = try await opensBeforeTheSessionComes(from: "mac")

        #expect(commands.carriedSettings == [true])
        #expect(built == 1)
    }
}
