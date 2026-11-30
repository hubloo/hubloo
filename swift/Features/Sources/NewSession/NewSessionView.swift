import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// NewSessionView is the empty session of ⌘N, in the centre of the window, without an inspector:
/// the "Machine ⌄ / Dossier ⌄" line, the welcome and the composer. Sending plays one movement: the
/// welcome leaves upwards, the composer slides to the bottom as it widens, the message rises into
/// place with a light bounce and the activity line appears; once the service announces the session,
/// the window opens it.
public struct NewSessionView: View {
    let builder: SessionSettingsBuilder
    @State private var model = NewSessionModel()
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation
    @Environment(\.theme) private var theme

    /// NewSessionView sends the secrets of secrets with the settings of a new session.
    public init(secrets: any SecretStore) {
        builder = SessionSettingsBuilder(secrets: secrets)
    }

    public var body: some View {
        let sessions = store.sessions()
        let machines = NewSessionChoices.machines(info: store.machineInfo, entries: settings.settings.machines)
        VStack(spacing: Spacing.m) {
            if model.isSent {
                conversation
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                Spacer(minLength: 0)
                welcome(machines: machines, sessions: sessions)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            composer
                .frame(maxWidth: model.isSent ? .infinity : Size.chat)
            if !model.isSent {
                Spacer(minLength: 0)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.ample, value: model.isSent)
        .onChange(of: machines, initial: true) { _, machines in
            if model.machineID == nil || !machines.contains(where: { $0.id == model.machineID }) {
                model.machineID = NewSessionChoices.defaultMachine(machines, sessions: sessions)
            }
        }
        .onChange(of: model.machineID, initial: true) {
            model.folder = NewSessionChoices.defaultFolder(
                on: model.machineID, openProject: navigation.openProject, sessions: sessions)
        }
        .onChange(of: appearedSessionID) { _, id in
            guard let id else { return }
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

    private func welcome(machines: [MachineChoice], sessions: [Hubloo_V1_Session]) -> some View {
        VStack(spacing: Spacing.sm) {
            LocationLine(
                model: model, machines: machines,
                projects: NewSessionChoices.projects(
                    on: model.machineID, sessions: sessions, order: settings.settings.order))
            Text("Sur quoi on travaille ?")
                .textStyle(.title)
        }
    }

    @ViewBuilder private var conversation: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if let sentText = model.sentText {
                UserBubble(sentText)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            Spacer(minLength: 0)
            if settings.settings.appearance.showActivityLine, let sentAt = model.sentAt {
                TimelineView(.periodic(from: sentAt, by: 1)) { context in
                    ActivityLine(phase: .sending, elapsed: context.date.timeIntervalSince(sentAt))
                }
                .transition(.opacity)
            }
        }
        .padding(.top, Spacing.xl)
    }

    private var composer: some View {
        GlassComposer {
            TextField("Écris à Claude…", text: $model.text, axis: .vertical)
                .textFieldStyle(.plain)
                .textStyle(.text)
                .lineLimit(1...8)
                .disabled(model.isSent)
                .onSubmit(send)
            HStack(spacing: Spacing.xs) {
                SettingChip(
                    SettingChoices.modelOptions(keeping: modelID),
                    selection: Binding(get: { modelID }, set: { model.model = $0 }))
                SettingChip(
                    SettingChoices.effortOptions,
                    selection: Binding(
                        get: { model.effort ?? settings.settings.sessions.effort?.rawValue ?? "" },
                        set: { model.effort = $0 }))
                SettingChip(
                    SettingChoices.modeOptions,
                    selection: Binding(
                        get: { model.permissionMode ?? settings.settings.sessions.permissionMode.rawValue },
                        set: { model.permissionMode = $0 }))
                Spacer(minLength: Spacing.s)
                if model.phase == .failed {
                    Image(.alert)
                        .iconSize(.medium)
                        .foregroundStyle(theme.danger)
                        .help("La session n'a pas pu démarrer")
                        .accessibilityLabel("La session n'a pas pu démarrer")
                }
                SendButton(isRunning: false, isEnabled: model.canSend, action: send)
            }
        }
    }

    private var modelID: String {
        model.model ?? settings.settings.sessions.model
    }

    /// appearedSessionID is the created session once the store holds it.
    private var appearedSessionID: String? {
        model.createdSessionID.flatMap { store.session($0)?.id }
    }

    private func send() {
        guard model.canSend else { return }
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
