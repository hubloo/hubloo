import DesignSystem
import FeatureCore
import Kit
import SwiftUI
import UniformTypeIdentifiers

/// NewSessionView is the empty session of ⌘N, in the centre of the window, without an inspector:
/// the "Machine ⌄ / Dossier ⌄" line, the welcome and the composer. Sending plays one movement, paced
/// by SendChoreography: the welcome leaves upwards, the composer slides to the bottom as it widens,
/// the message rises from the field into its bubble and the activity line appears; once the service
/// announces the session and the message is in place, the window opens it. The sent layout is the
/// one of the chat, which starts a short conversation at its top, so the chat takes over with the
/// message exactly where it stands.
///
/// As the chat beside of ⌘D, it starts on the machine and in the folder of the chat it was opened
/// beside, and its session takes its place in the group of that chat.
public struct NewSessionView: View {
    let builder: SessionSettingsBuilder
    /// draft is the chat beside this view is, nil for the new session of ⌘N.
    let draft: ChatDraft?
    @State private var model = NewSessionModel()
    @State private var stage = SendChoreography.Stage.composing
    /// shownMessage is the message the movement carries. The view keeps its own copy, set as the
    /// message leaves, so the message is there from the first frame and stays while a refusal
    /// plays the movement back.
    @State private var shownMessage: String?
    /// isFocused says the field holds the focus: it takes it each time the screen shows and each
    /// time the new session is asked for again, so the first message is typed at once.
    @State private var isFocused = false
    /// isImporting says the paperclip shows its file panel.
    @State private var isImporting = false
    @Namespace private var motion
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation
    /// connections tells the machines a session may be created on; none in a view shown without the
    /// app.
    @Environment(MachineConnections.self) private var connections: MachineConnections?
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The models the machine of the session serves, once it answered; the list of the app until then.
    @State private var servedModels: [ModelChoice] = []
    /// The model and the effort the machine of the session runs a session that names none with.
    @State private var defaults: ModelDefaults?
    /// Whether defaults are those the machine told last.
    @State private var defaultsAreCurrent = true

    /// NewSessionView sends the secrets of secrets with the settings of a new session; draft makes it
    /// the chat beside of ⌘D.
    public init(secrets: any SecretStore, draft: ChatDraft? = nil) {
        builder = SessionSettingsBuilder(secrets: secrets)
        self.draft = draft
    }

    public var body: some View {
        let sessions = store.sessions()
        let machines = NewSessionChoices.machines(
            info: store.machineInfo, entries: settings.settings.machines,
            canCreate: { connections?.canCreateSessions(on: $0) ?? true })
        VStack(spacing: 0) {
            if stage.showsWelcome {
                Spacer(minLength: 0)
                welcome(machines: machines, sessions: sessions)
                    .padding(.bottom, Spacing.m)
                    .padding(.horizontal, Spacing.xl)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                conversation
            }
            composer
                .frame(maxWidth: stage.isDocked ? Size.composer : Size.chat)
                .padding(.horizontal, Spacing.xl)
            if stage.showsWelcome {
                Spacer(minLength: 0)
                Spacer(minLength: 0)
            }
        }
        .padding(.top, stage.showsWelcome ? Spacing.l : 0)
        .padding(.bottom, Spacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            isFocused = true
            // A chat beside gets back what was written in it before it left the screen.
            if let draft, let text = navigation.draftTexts[draft.anchorSessionID] { model.text = text }
        }
        .onChange(of: model.text) { _, text in
            if let draft, !model.isSent { navigation.draftTexts[draft.anchorSessionID] = text }
        }
        .onChange(of: navigation.newSessionFocusRequest) { if draft == nil { isFocused = true } }
        .onChange(of: navigation.composerFocusRequest) { _, request in
            if let draft, request?.sessionID == draft.focusKey { isFocused = true }
        }
        .onChange(of: machines, initial: true) { _, machines in
            if model.machineID == nil || !machines.contains(where: { $0.id == model.machineID }) {
                let beside = draft?.machineID.flatMap { id in machines.contains { $0.id == id } ? id : nil }
                model.machineID = beside ?? NewSessionChoices.defaultMachine(machines, sessions: sessions)
            }
        }
        .task(id: model.machineID) { await loadDefaults(on: model.machineID) }
        .onChange(of: model.machineID, initial: true) { old, new in
            servedModels = []
            if let draft, draft.machineID == new, let folder = draft.folder {
                model.folder = folder
                return
            }
            let folders = settings.settings.folders
            // Another machine takes the same folder of the list there, or none: the user browses.
            if let old, let new, old != new, let folder = model.folder {
                model.folder = NewSessionChoices.carried(folder, from: old, to: new, folders: folders)
                return
            }
            model.folder = NewSessionChoices.defaultFolder(
                on: new, openFolder: navigation.openFolder, sessions: sessions, folders: folders)
        }
        .task(id: model.isSent) { await play(isSent: model.isSent) }
        .onChange(of: SendChoreography.sessionToOpen(at: stage, appeared: appearedSessionID)) { _, id in
            // The columns animate the arrival of the inspector and the swap of the centre.
            guard let id else { return }
            open(id)
        }
        .task(id: model.createdSessionID) {
            // The event of a created session may be slow, or lost with the stream: the window opens
            // it after a while all the same, rather than staying on the sending.
            guard let id = model.createdSessionID else { return }
            try? await Task.sleep(for: NewSessionModel.appearanceTimeout)
            if !Task.isCancelled { open(id) }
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
        let folders = settings.settings.folders
        return VStack(spacing: Spacing.sm) {
            LocationLine(
                model: model, machines: machines,
                folders: NewSessionChoices.folders(on: model.machineID, folders: folders),
                recents: NewSessionChoices.recents(on: model.machineID, sessions: sessions, folders: folders))
            Text("What are we working on?", bundle: #bundle)
                .textStyle(.title)
        }
    }

    /// conversation is the room the sent message rises into, laid as the chat lays its title and its
    /// first row: the whole width, less the sides of the chat.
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
                // Over the start of the composer, as the chat shows it.
                .frame(maxWidth: Size.composer, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.bottom, Spacing.m)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, Spacing.chatSide)
        .transition(.opacity)
    }

    private var composer: some View {
        GlassComposer {
            if stage.showsWelcome, !model.attachments.images.isEmpty {
                FlowLayout {
                    ForEach(model.attachments.images) { image in
                        ImageChip(image.thumbnail.image) { model.attachments.remove(image.id) }
                    }
                }
            }
            input
                .disabled(model.isSent)
                // Once sent, the field is empty and stays out of sight, so only the message moves.
                .opacity(stage.showsWelcome ? 1 : 0)
                .overlay(alignment: .topLeading) {
                    // The message stays where it was typed while the composer docks, then rises
                    // from there into its bubble.
                    if stage.showsMessageInField, let shownMessage {
                        Text(shownMessage)
                            .textStyle(.text)
                            .lineLimit(1...ComposerInputMetrics.maxLines)
                            .matchedGeometryEffect(id: MessageID.sent, in: motion)
                            .allowsHitTesting(false)
                    }
                }
            HStack(spacing: Spacing.xs) {
                PlainIconButton(.paperclip, help: String(localized: "Attach", bundle: #bundle)) { isImporting = true }
                    .disabled(model.isSent)
                let selection = selection
                ModelPicker(
                    selection.content, title: String(localized: "Model", bundle: #bundle),
                    onOpen: {
                        // The machine may start an agent to answer: it is asked when the panel opens.
                        let machineID = model.machineID
                        Task {
                            let served = await MachineModels.load(on: machineID, from: store)
                            if model.machineID == machineID, !served.isEmpty { servedModels = served }
                        }
                    },
                    onChoose: { model.choose($0, in: selection) })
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
                        .help(failureText)
                        .accessibilityLabel(failureText)
                }
                SendButton(isRunning: false, isEnabled: model.canSend, action: send)
            }
        }
        .fileImporter(
            isPresented: $isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true,
            onCompletion: attach
        )
        .onDrop(of: DroppedImages.types, isTargeted: nil) { providers in
            !model.isSent && DroppedImages.load(providers) { model.attachments.attach($0) }
        }
    }

    /// The text of the composer of the chat, which takes the images of a paste or a drop: Return
    /// sends, ⇧Return or ⌥Return breaks the line.
    private var input: ComposerInput {
        #if canImport(AppKit)
            ComposerInput(
                placeholder, text: $model.text, isFocused: $isFocused, onKey: key,
                images: .attaching(to: model.attachments))
        #else
            ComposerInput(placeholder, text: $model.text, isFocused: $isFocused, onKey: key)
        #endif
    }

    /// failureText says why the session did not start: an image the service refused, or anything else.
    private var failureText: String {
        model.failure == .imageRefused
            ? SendFailure.imageRefused.text : String(localized: "The session could not start", bundle: #bundle)
    }

    /// attach attaches the images the paperclip picked, and mentions the other files in the text.
    private func attach(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result else { return }
        let split = Attachments.split(urls)
        model.attachments.attach(split.images.map(PastedImage.file))
        model.text = Attachments.appending(split.others.map(\.path), to: model.text)
    }

    /// MessageID names the sent message in the namespace of the movement, from the field to its bubble.
    private enum MessageID: Hashable {
        case sent
    }

    /// key takes Return, which sends; the text keeps the other keys.
    private func key(_ key: ComposerKey) -> Bool {
        guard key == .submit else { return false }
        send()
        return true
    }

    /// send takes the first stage of the movement in the same update as the press, then sends. Images
    /// still being prepared are waited for first: the movement starts only for a message that leaves.
    private func send() {
        guard model.canSend, stage.showsWelcome else { return }
        if model.attachments.preparing > 0 {
            Task {
                await model.attachments.prepared()
                send()
            }
            return
        }
        let text = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A message of images alone has no text to carry: the chat shows its images once it opens.
        shownMessage = text.isEmpty ? nil : text
        if let first = SendChoreography.steps(isSent: true, animated: animated).first {
            withAnimation(SendChoreography.animation(into: first.stage, animated: animated)) {
                stage = first.stage
            }
        }
        Task {
            await model.send(in: store, settings: settings.settings, builder: builder) { machineID, folder in
                // A new chat brings its folder into the list of the user.
                await FolderKeeper.add(folder, on: machineID, store: store, settings: settings)
            }
        }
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

extension NewSessionView {
    /// What the model picker shows: the model and the effort the session will name, among the
    /// models of its machine, else those of the app.
    private var selection: ModelSelection {
        model.selection(
            over: settings.settings.sessions, models: SettingChoices.models(served: servedModels), defaults: defaults,
            defaultsAreCurrent: defaultsAreCurrent)
    }

    /// Asks the machine which model and effort a session that names none runs, for the picker to
    /// show them, again a few times while it tells none current. The session still names none: the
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

    /// placeholder invites the first message while the welcome shows.
    private var placeholder: String {
        stage.showsWelcome ? String(localized: "Write to Claude…", bundle: #bundle) : ""
    }

    /// appearedSessionID is the created session once the store holds it.
    private var appearedSessionID: String? {
        model.createdSessionID.flatMap { store.session($0)?.id }
    }

    /// open shows the session the first message created: in place of the new session, or, for the
    /// chat beside, in the group of the chat it was opened beside.
    fileprivate func open(_ sessionID: String) {
        if let draft {
            navigation.fillDraft(draft, with: sessionID)
        } else if navigation.selection == .newSession {
            navigation.open(sessionID)
        }
    }
}
