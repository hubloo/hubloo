import Composer
import Kit
import Testing

@MainActor
@Suite struct ComposerRelaunchTests {
    private func model(_ session: Hubloo_V1_Session) -> (ComposerModel, RecordingCommands) {
        let commands = RecordingCommands()
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(session), outbox: ComposerOutbox(), commands: commands)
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
}
