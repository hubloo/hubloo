import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// NewSessionView is the empty session of ⌘N, in the centre of the window, without an inspector:
/// the "Machine ⌄ / Dossier ⌄" line, the welcome and the composer. Sending plays one movement, paced
/// by SendChoreography: the welcome leaves upwards, the composer slides to the bottom as it widens,
/// the message rises from the field into its bubble and the activity line appears; once the service
/// announces the session and the message is in place, the window opens it. The sent layout is the
/// one of the chat, which starts a short conversation at its top, so the chat takes over with the
/// message exactly where it stands.
public struct NewSessionView: View {
    let builder: SessionSettingsBuilder
    @State private var model = NewSessionModel()
    @State private var stage = SendChoreography.Stage.composing
    /// shownMessage is the message the movement carries. The view keeps its own copy, set as the
    /// message leaves, so the message is there from the first frame and stays while a refusal
    /// plays the movement back.
    @State private var shownMessage: String?
    @Namespace private var motion
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The models the machine of the session serves, once it answered; the list of the app until then.
    @State private var servedModels: [ModelChoice] = []
    /// The model and the effort the machine of the session runs a session that names none with.
    @State private var defaults: ModelDefaults?
    /// Whether defaults are those the machine told last.
    @State private var defaultsAreCurrent = true

    /// NewSessionView sends the secrets of secrets with the settings of a new session.
    public init(secrets: any SecretStore) {
        builder = SessionSettingsBuilder(secrets: secrets)
    }

    public var body: some View {
        let sessions = store.sessions()
        let machines = NewSessionChoices.machines(info: store.machineInfo, entries: settings.settings.machines)
        VStack(spacing: 0) {
            if stage.showsWelcome {
                Spacer(minLength: 0)
                welcome(machines: machines, sessions: sessions)
                    .padding(.bottom, Spacing.m)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                conversation
            }
            composer
                .frame(maxWidth: stage.isDocked ? Size.readableChat : Size.chat)
            if stage.showsWelcome {
                Spacer(minLength: 0)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.top, stage.showsWelcome ? Spacing.l : 0)
        .padding(.bottom, Spacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: machines, initial: true) { _, machines in
            if model.machineID == nil || !machines.contains(where: { $0.id == model.machineID }) {
                model.machineID = NewSessionChoices.defaultMachine(machines, sessions: sessions)
            }
        }
        .task(id: model.machineID) { await loadDefaults(on: model.machineID) }
        .onChange(of: model.machineID, initial: true) {
            servedModels = []
            model.folder = NewSessionChoices.defaultFolder(
                on: model.machineID, openProject: navigation.openProject, sessions: sessions,
                lookup: ProjectLookup(store: store, sessions: sessions))
        }
        .task(id: model.isSent) { await play(isSent: model.isSent) }
        .onChange(of: SendChoreography.sessionToOpen(at: stage, appeared: appearedSessionID)) { _, id in
            // The columns animate the arrival of the inspector and the swap of the centre.
            guard let id, navigation.selection == .newSession else { return }
            navigation.open(id)
        }
        .task(id: model.createdSessionID) {
            // The event of a created session may be slow, or lost with the stream: the window opens
            // it after a while all the same, rather than staying on the sending.
            guard let id = model.createdSessionID else { return }
            try? await Task.sleep(for: NewSessionModel.appearanceTimeout)
            if !Task.isCancelled, navigation.selection == .newSession { navigation.open(id) }
        }
    }

    /// animated says the settings and the Mac let the screen move.
    private var animated: Bool {
        settings.settings.appearance.animates(reduceMotion: reduceMotion)
    }

    /// play walks the stages of the movement, each in its own animation; a new sending or a refusal
    /// cancels the walk where it stands. send already took the first stage, which play finds
    /// reached.
    private func play(isSent: Bool) async {
        for step in SendChoreography.steps(isSent: isSent, animated: animated) {
            if step.delay > .zero {
                try? await Task.sleep(for: step.delay)
                if Task.isCancelled { return }
            }
            withAnimation(SendChoreography.animation(into: step.stage, animated: animated)) {
                stage = step.stage
            }
        }
    }

    private func welcome(machines: [MachineChoice], sessions: [Hubloo_V1_Session]) -> some View {
        let lookup = ProjectLookup(store: store, sessions: sessions)
        return VStack(spacing: Spacing.sm) {
            LocationLine(
                model: model, machines: machines,
                projects: NewSessionChoices.projects(
                    on: model.machineID, sessions: sessions, order: settings.settings.order, lookup: lookup),
                recents: NewSessionChoices.recents(on: model.machineID, sessions: sessions, lookup: lookup))
            Text("What are we working on?", bundle: #bundle)
                .textStyle(.title)
        }
    }

    /// conversation is the room the sent message rises into, laid as the chat lays its title and its
    /// first row.
    private var conversation: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The room of the title of the chat, with its paddings.
            Text(verbatim: " ")
                .textStyle(.heading)
                .hidden()
                .padding(.top, Spacing.l)
                .padding(.bottom, Spacing.m)
            if stage.showsBubble, let shownMessage {
                UserBubble(shownMessage)
                    .matchedGeometry(id: MessageID.sent, in: motion)
                    .padding(.top, Spacing.xl)
            }
            Spacer(minLength: 0)
            if stage.showsActivity, settings.settings.appearance.showActivityLine, let sentAt = model.sentAt {
                TimelineView(.periodic(from: sentAt, by: 60)) { context in
                    ActivityLine(phase: .sending, elapsed: context.date.timeIntervalSince(sentAt))
                }
                .padding(.bottom, Spacing.m)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: Size.readableChat, maxHeight: .infinity, alignment: .top)
        .transition(.opacity)
    }

    private var composer: some View {
        GlassComposer {
            TextField(placeholder, text: $model.text, axis: .vertical)
                .textFieldStyle(.plain)
                .textStyle(.text)
                .lineLimit(1...8)
                .disabled(model.isSent)
                .onSubmit(send)
                // Once sent, the field is empty and stays out of sight, so only the message moves.
                .opacity(stage.showsWelcome ? 1 : 0)
                .overlay(alignment: .topLeading) {
                    // The message stays where it was typed while the composer docks, then rises
                    // from there into its bubble.
                    if stage.showsMessageInField, let shownMessage {
                        Text(shownMessage)
                            .textStyle(.text)
                            .lineLimit(1...8)
                            .matchedGeometryEffect(id: MessageID.sent, in: motion)
                            .allowsHitTesting(false)
                    }
                }
            HStack(spacing: Spacing.xs) {
                SettingChip(
                    SettingChoices.modelOptions(keeping: modelID, served: servedModels, defaults: defaults),
                    selection: Binding(get: { modelID }, set: { model.model = $0 }),
                    title: String(localized: "Model", bundle: #bundle),
                    label: ShownSettings.modelLabel(
                        named: modelID, defaults: defaults, current: defaultsAreCurrent, in: servedModels),
                    onOpen: {
                        // The machine may start an agent to answer: it is asked when the menu opens.
                        let machineID = model.machineID
                        Task {
                            let served = await MachineModels.load(on: machineID, from: store)
                            if model.machineID == machineID { servedModels = served }
                        }
                    })
                SettingChip(
                    SettingChoices.effortOptions(
                        current: effortID, model: modelID.isEmpty ? defaults?.model ?? "" : modelID,
                        served: servedModels,
                        machine: ShownSettings.machineEffort(
                            model: modelID, effort: effortID, defaults: defaults, running: nil)),
                    selection: Binding(
                        get: { effortID },
                        set: { model.effort = $0 }), title: String(localized: "Effort", bundle: #bundle),
                    label: ShownSettings.effortLabel(
                        named: effortID, model: modelID, defaults: defaults, current: defaultsAreCurrent))
                SettingChip(
                    SettingChoices.modeOptions,
                    selection: Binding(
                        get: { model.permissionMode ?? settings.settings.sessions.permissionMode.rawValue },
                        set: { model.permissionMode = $0 }), title: String(localized: "Mode", bundle: #bundle))
                Spacer(minLength: Spacing.s)
                if model.phase == .failed {
                    Image(.alert)
                        .iconSize(.medium)
                        .foregroundStyle(theme.danger)
                        .help(LocalizedStringResource("The session could not start", bundle: #bundle))
                        .accessibilityLabel(LocalizedStringResource("The session could not start", bundle: #bundle))
                }
                SendButton(isRunning: false, isEnabled: model.canSend, action: send)
            }
        }
    }

    /// placeholder invites the first message while the welcome shows.
    private var placeholder: String {
        stage.showsWelcome ? String(localized: "Write to Claude…", bundle: #bundle) : ""
    }

    /// The model the session will name: the one chosen here, else the one of the settings; empty
    /// leaves it to the settings of the machine, whose model the chip shows.
    private var modelID: String {
        model.model ?? settings.settings.sessions.model
    }

    /// The effort the session will name, chosen as its model is.
    private var effortID: String {
        model.effort ?? settings.settings.sessions.effort?.rawValue ?? ""
    }

    /// Asks the machine which model and effort a session that names none runs, for the chips to show
    /// them, again a few times while it tells none current. The session still names none: the
    /// settings of the machine decide as it starts.
    private func loadDefaults(on machineID: String?) async {
        defaults = MachineModels.defaults(on: machineID, from: store)
        defaultsAreCurrent = MachineModels.defaultsAreCurrent(on: machineID, from: store)
        await MachineModels.loadDefaults(on: machineID, from: store) { served in
            guard model.machineID == machineID else { return }
            if !served.isEmpty { servedModels = served }
            defaults = MachineModels.defaults(on: machineID, from: store) ?? defaults
            defaultsAreCurrent = MachineModels.defaultsAreCurrent(on: machineID, from: store)
        }
    }

    /// appearedSessionID is the created session once the store holds it.
    private var appearedSessionID: String? {
        model.createdSessionID.flatMap { store.session($0)?.id }
    }

    /// MessageID names the sent message in the namespace of the movement, from the field to its bubble.
    private enum MessageID: Hashable {
        case sent
    }

    /// send takes the first stage of the movement in the same update as the press, then sends.
    private func send() {
        guard model.canSend, stage.showsWelcome else { return }
        shownMessage = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = SendChoreography.steps(isSent: true, animated: animated).first {
            withAnimation(SendChoreography.animation(into: first.stage, animated: animated)) {
                stage = first.stage
            }
        }
        Task { await model.send(in: store, settings: settings.settings, builder: builder) }
    }
}

#Preview("Light", traits: .fixedLayout(width: Size.settingsWidth, height: Size.settingsHeight)) {
    NewSessionView(secrets: InMemorySecretStore())
        .surface(.card)
        .padding(Spacing.s)
        .previewEnvironment(.light)
}

#Preview("Dark", traits: .fixedLayout(width: Size.settingsWidth, height: Size.settingsHeight)) {
    NewSessionView(secrets: InMemorySecretStore())
        .surface(.card)
        .padding(Spacing.s)
        .previewEnvironment(.dark)
}
