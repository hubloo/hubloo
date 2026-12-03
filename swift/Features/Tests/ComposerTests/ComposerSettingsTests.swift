import Composer
import FeatureCore
import Kit
import Testing

/// The settings of the app the composer follows: the mode a session without one runs in, the
/// activity line.
@MainActor
@Suite struct ComposerSettingsTests {
    /// Settings of the app whose sessions run in Plan.
    private func settings(change: (inout AppSettings) -> Void = { _ in }) throws -> SettingsModel {
        let settings = PreviewFixtures.settingsModel()
        try settings.update {
            $0.sessions.permissionMode = .plan
            change(&$0)
        }
        return settings
    }

    private func model(_ session: Hubloo_V1_Session, settings: SettingsModel) -> (ComposerModel, RecordingCommands) {
        let commands = RecordingCommands()
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(session), commands: commands,
            settings: settings)
        return (model, commands)
    }

    @Test func aSessionWithoutModeShowsTheModeItsAgentStartsIn() async throws {
        let (model, commands) = model(Sessions.session(mode: ""), settings: try settings())
        #expect(model.mode == .default, "the agent of a session given no mode starts in Ask")
        await model.cycleMode()
        #expect(commands.commands == [.update(title: nil, model: nil, effort: nil, mode: "auto")])
    }

    @Test func anImportedSessionShowsTheModeItsRelaunchGivesIt() async throws {
        let settings = try settings()
        var imported = Sessions.session()
        imported.imported = true
        imported.clearSettings()
        let (model, _) = model(imported, settings: settings)
        var sent: SessionSnapshot?
        model.relaunch = Relaunch(
            settings: {
                let snapshot = SessionSettingsBuilder.build(from: settings.settings, secrets: SessionSecrets())
                sent = snapshot
                return snapshot
            },
            relaunched: { _ in })
        let shown = model.mode

        model.text = "on reprend"
        await model.submit()

        #expect(shown == .plan)
        #expect(sent?.permissionMode == shown.rawValue, "the mode shown is the one the relaunch starts the agent in")
    }

    @Test func anImportedSessionWithoutRelaunchShowsTheDefaultOfTheAgent() throws {
        var imported = Sessions.session()
        imported.imported = true
        imported.clearSettings()
        let (model, _) = model(imported, settings: try settings())
        #expect(model.mode == .default)
    }

    @Test func anImportedSessionWhoseRelaunchIsRefusedShowsTheDefaultOfTheAgent() throws {
        // A relaunch refused, as for a session of a machine of the network, sends no settings: the
        // agent starts in the default of its service.
        var imported = Sessions.session()
        imported.imported = true
        imported.clearSettings()
        let (model, _) = model(imported, settings: try settings())
        model.relaunch = Relaunch(
            allowed: { false },
            settings: { SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets()) },
            relaunched: { _ in })
        #expect(model.mode == .default)
    }

    @Test func aSessionWithAModeKeepsItWhateverTheSettingsSay() throws {
        let (model, _) = model(Sessions.session(mode: "acceptEdits"), settings: try settings())
        #expect(model.mode == .acceptEdits)
    }

    @Test func theSettingsCanHideTheActivityLineAtOnce() throws {
        let settings = try settings()
        let (model, _) = model(Sessions.session(state: .working), settings: settings)
        #expect(model.showsActivityLine)
        try settings.update { $0.appearance.showActivityLine = false }
        #expect(!model.showsActivityLine)
        #expect(model.activity == nil)

        let hidden = try self.settings { $0.appearance.showActivityLine = false }
        let (built, _) = self.model(Sessions.session(state: .working), settings: hidden)
        #expect(!built.showsActivityLine, "a composer built with the settings follows them from the start")
    }
}
