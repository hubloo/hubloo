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
        var builtFor: [String] = []
        var relaunched: [String] = []
        model.relaunch = Relaunch(
            settings: { machineID in
                builtFor.append(machineID)
                return try await Store.preparedInClear(
                    SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets()), machineID: machineID)
            },
            relaunched: { relaunched.append($0) })

        model.text = "on reprend"
        await model.submit()

        #expect(commands.commands == [.send("on reprend", now: false)])
        #expect(commands.carriedSettings == [true])
        #expect(builtFor == [PreviewFixtures.machineID], "the settings are built for the machine of the session")
        #expect(relaunched == [Sessions.id])
    }

    @Test func sendsASessionWithSettingsItsMessageAlone() async {
        let (model, commands) = model(Sessions.session())
        var relaunched: [String] = []
        model.relaunch = Relaunch(
            settings: { _ in
                try await Store.preparedInClear(
                    SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets()))
            },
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
            settings: { _ in throw SecretStoreError.unreadable }, relaunched: { relaunched.append($0) })

        model.text = "on reprend"
        await model.submit()

        #expect(commands.commands.isEmpty)
        #expect(model.text == "on reprend")
        #expect(relaunched.isEmpty)
    }

    /// opensBeforeTheSessionComes opens the chat of an imported session the store does not hold yet,
    /// then brings the session from the machine machineID; it sends a message and returns what went,
    /// and the machines the settings were prepared for.
    private func opensBeforeTheSessionComes(from machineID: String) async throws -> (RecordingCommands, [String]) {
        let store = Store()
        let commands = RecordingCommands()
        let model = ComposerModel(sessionID: Sessions.id, store: store, commands: commands)
        var preparedFor: [String] = []
        model.relaunch = Relaunch(
            settings: { machineID in
                preparedFor.append(machineID)
                return try await Store.preparedInClear(
                    SessionSettingsBuilder.build(
                        from: AppSettings(), secrets: SessionSecrets(anthropicAPIKey: "sk-ant-secret")),
                    machineID: machineID)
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
        return (commands, preparedFor)
    }

    @Test func preparesTheSettingsForTheMachineASessionCameFromAfterTheChatOpened() async throws {
        for machineID in ["turing", "mac"] {
            let (commands, preparedFor) = try await opensBeforeTheSessionComes(from: machineID)

            #expect(commands.commands == [.send("on reprend", now: false)])
            #expect(commands.carriedSettings == [true])
            #expect(preparedFor == [machineID], "prepared for the machine of the session as the message goes")
        }
    }

    @Test func preparesNoSettingsForASessionTheStoreDoesNotHoldYet() async throws {
        let store = Store()
        let commands = RecordingCommands()
        let model = ComposerModel(sessionID: Sessions.id, store: store, commands: commands)
        var prepared = 0
        model.relaunch = Relaunch(
            settings: { machineID in
                prepared += 1
                return try await Store.preparedInClear(
                    SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets()), machineID: machineID)
            },
            relaunched: { _ in })

        model.text = "on reprend"
        await model.submit()

        #expect(prepared == 0, "a session not held yet takes no settings")
    }
}
