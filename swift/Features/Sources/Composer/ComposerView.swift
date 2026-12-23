import DesignSystem
import FeatureCore
import Kit
import SwiftUI
import UniformTypeIdentifiers

/// DockContent is a dock another screen puts in place of the composer: the chat asks there what
/// to restore when it rewinds.
public struct DockContent {
    public let question: String
    public let subject: String?
    public let actions: [DockAction]

    public init(question: String, subject: String? = nil, actions: [DockAction]) {
        self.question = question
        self.subject = subject
        self.actions = actions
    }
}

/// The composer of a session, on its own: it builds its model once, when it first appears. Give it
/// an `.id` of its session where the session changes.
public struct ComposerScreen: View {
    let sessionID: String
    let store: Store
    let settings: SettingsModel?
    @State private var model: ComposerModel?

    /// The composer of the session sessionID, sending through the Store, following the settings of
    /// the app.
    public init(sessionID: String, store: Store, settings: SettingsModel? = nil) {
        self.sessionID = sessionID
        self.store = store
        self.settings = settings
    }

    public var body: some View {
        if let model {
            ComposerView(model: model)
        } else {
            Color.clear.onAppear {
                model = ComposerModel(sessionID: sessionID, store: store, settings: settings)
            }
        }
    }
}

/// The composer of a session: the line of a lost connection and the activity line above a glass
/// bubble that holds the text, the paperclip, the model picker, the Mode chip and the round button,
/// and the "/" and "@" lists, which open above it, over the conversation. A question of the agent,
/// or the dock of another screen, replaces the bubble until it is answered.
public struct ComposerView: View {
    @Bindable private var model: ComposerModel
    private let dock: DockContent?
    /// regainsFocus says the text takes the focus back as the window comes forward again, while its
    /// chat is the active one: not while the chat rewinds, which holds the keys.
    private let regainsFocus: Bool
    @State private var isImporting = false
    @State private var textFocus = TextFocus()
    /// The ids of the glass of the pills and the bubble, which their morphs follow.
    @Namespace private var glass
    @Environment(\.undoManager) private var undoManager
    @Environment(\.isActiveChat) private var isActiveChat
    @Environment(\.takesFocus) private var takesFocus
    /// Whether the chat is the small one beside the page of a task, whose chips may wrap.
    @Environment(\.isSmallChat) private var isSmallChat
    /// The navigation of the window, absent from a preview.
    @Environment(Navigation.self) private var navigation: Navigation?

    /// The composer of the given model; a dock, when given, replaces its bubble. regainsFocus false
    /// leaves the focus where it is as the window comes forward again.
    public init(model: ComposerModel, dock: DockContent? = nil, regainsFocus: Bool = true) {
        self.model = model
        self.dock = dock
        self.regainsFocus = regainsFocus
    }

    public var body: some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = BodyCount.record(.composer)
        let connection = model.connection
        let activity = model.activity
        let failure = shownFailure
        // The pills and the bubble are one group of glass: their spacing is the gap between them,
        // so they stand apart, and a pill that comes grows out of the bubble, then melts back in.
        GlassEffectContainer(spacing: Spacing.s) {
            VStack(alignment: .leading, spacing: Spacing.s) {
                if connection != nil || activity != nil || failure != nil {
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        // A lost connection takes the place of the activity line, which the model
                        // then leaves out.
                        if let connection {
                            GlassPill {
                                ConnectionLine(reading: connection) { Task { await model.retryConnection() } }
                            }
                            .glassEffectID(ComposerGlass.connection, in: glass)
                        }
                        if let activity {
                            GlassPill {
                                // The line counts the seconds from the start of the turn, and those
                                // left before a retry of the API: it redraws as each one ends.
                                TimelineView(.periodic(from: activity.tick, by: 1)) { context in
                                    ActivityLine(
                                        phase: activity.phase,
                                        elapsed: max(context.date.timeIntervalSince(activity.since), 0),
                                        detail: activity.detail(at: context.date), isStalled: activity.isStalled)
                                }
                            }
                            .glassEffectID(ComposerGlass.activity, in: glass)
                        }
                        if let failure {
                            GlassPill {
                                // A refused image stays refused: the user takes it out, then sends.
                                FailureLine(
                                    failure.text,
                                    retry: failure == .imageRefused ? nil : { Task { await model.retrySend() } })
                            }
                            .glassEffectID(ComposerGlass.failure, in: glass)
                        }
                    }
                    .layoutMark(.composerLines)
                }
                Group {
                    if let dock {
                        PermissionDock(dock.question, subject: dock.subject, isCode: false, actions: dock.actions)
                    } else if let prompt = model.prompt, case .questions(let questions) = prompt.kind {
                        QuestionDock(
                            questions,
                            choices: Binding(
                                get: { model.choices(for: prompt) }, set: { model.setChoices($0, for: prompt) }),
                            texts: Binding(get: { model.texts(for: prompt) }, set: { model.setTexts($0, for: prompt) }),
                            isFailed: model.isFailed(prompt), actions: actions(for: prompt))
                    } else if let prompt = model.prompt {
                        PermissionDock(
                            prompt.question, subject: prompt.subject, isCode: prompt.isCode, groups: prompt.folders,
                            actions: actions(for: prompt))
                    } else {
                        bubble
                    }
                }
                .glassEffectID(ComposerGlass.bubble, in: glass)
            }
        }
        .animation(
            Motion.standard, value: ComposerGlass.shown(connection: connection, activity: activity, failure: failure)
        )
        // The list stands above the composer, over the conversation, and takes none of its room:
        // the conversation, whose bottom inset is that room, stays where it is as the list opens.
        .overlay(alignment: .topLeading) {
            SuggestionList(
                model.suggestions, selectedID: model.selectedSuggestionID, onHighlight: { model.highlight($0) },
                onSelect: { model.accept($0) }
            )
            .frame(maxWidth: Size.chat, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .layoutMark(.composerSuggestions)
            .alignmentGuide(.top) { $0[.bottom] + Spacing.s }
        }
        .animation(Motion.standard, value: model.prompt)
        // Among chats side by side, the active one alone takes the focus as they appear.
        .onAppear { if isActiveChat, takesFocus { isFocused = true } }
        .onChange(of: navigation?.composerFocusRequest) { _, request in
            if request?.sessionID == model.sessionID { isFocused = true }
        }
        // The focus landing in the text of a chat makes it the active one.
        .onChange(of: isFocused) { _, focused in
            if focused, !isActiveChat { navigation?.activate(model.sessionID) }
        }
        // The picker shows the model and the effort the session runs, which its machine tells when
        // the session names none.
        .task(id: model.sessionID) { await model.loadDefaultsIfNeeded() }
        // The "/" list opens on the commands as "/" is typed, the machine asked for them already.
        .task(id: model.sessionID) { await model.loadCommands() }
        .focusedSceneValue(\.chatDockCommands, isActiveChat ? dockCommands : nil)
    }

    /// The failure of the last send, shown above the bubble while neither a dock nor a question of
    /// the agent takes its place.
    private var shownFailure: SendFailure? {
        guard dock == nil, model.prompt == nil else { return nil }
        return model.sendFailure
    }

    /// The commands the menu bar runs while the text has the focus, the same its keys run here.
    private var keyCommands: ChatKeyCommands {
        let model = model
        var commands = ChatKeyCommands()
        if model.stopsOnEscape {
            commands.stop = { Task { await model.escape() } }
        }
        commands.rewind = model.onRewind
        commands.cycleMode = { Task { await model.cycleMode() } }
        return commands
    }

    /// The command of the menu bar that answers the dock shown, if any, as its Return key does.
    private var dockCommands: ChatKeyCommands? {
        let shown: [DockAction]? =
            if let dock { dock.actions } else if let prompt = model.prompt { actions(for: prompt) } else { nil }
        return shown.map { ChatKeyCommands(validate: DockKeys.validation(in: $0)) }
    }

    private var bubble: some View {
        GlassComposer {
            if !model.pastes.isEmpty || !model.images.isEmpty {
                FlowLayout {
                    ForEach(model.images) { image in
                        ImageChip(image.thumbnail.image, isPreview: image.isPreview) { model.removeImage(image.id) }
                    }
                    ForEach(model.pastes) { paste in
                        PastedTextPill(
                            lineCount: paste.lineCount, help: String(localized: "Show in the text", bundle: #bundle),
                            onRemove: { model.removePaste(paste.id, undoManager: undoManager) },
                            action: { model.expandPaste(paste.id, undoManager: undoManager) })
                    }
                }
            }
            input
                .focusedValue(\.chatKeyCommands, isFocused ? keyCommands : nil)
                // The text is a view of AppKit: the scene carries its commands too, while it has the
                // focus, in case the focus of SwiftUI does not reach into it.
                .focusedSceneValue(\.chatKeyCommands, isFocused ? keyCommands : nil)
            let bar = isSmallChat ? AnyLayout(ComposerBar()) : AnyLayout(HStackLayout(spacing: Spacing.xs))
            bar {
                PlainIconButton(.paperclip, help: String(localized: "Attach", bundle: #bundle)) { isImporting = true }
                ModelPicker(
                    model.selection.content, title: String(localized: "Model", bundle: #bundle),
                    onOpen: { Task { await model.loadModels() } },
                    onChoose: { choice in Task { await model.choose(choice) } })
                SettingChip(
                    SessionSettingsMenus.modeOptions,
                    selection: selection(model.mode.rawValue) { await model.selectMode($0) },
                    title: String(localized: "Mode", bundle: #bundle))
                if !isSmallChat { Spacer() }
                SendButton(isRunning: model.showsStop, isEnabled: model.canSend) {
                    Task { await model.pressRoundButton() }
                }
                .composerBarEnd()
            }
        }
        .fileImporter(
            isPresented: $isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true,
            onCompletion: { if case .success(let urls) = $0 { model.take(DroppedFiles(urls)) } }
        )
        .onDrop(of: DroppedFiles.types, isTargeted: nil) { providers in
            DroppedFiles.load(providers) { model.take($0) }
        }
    }

    /// The text of the composer, which hands the images of a paste or a drop to the model. The text
    /// of the active chat takes the focus back as the window comes forward again.
    private var input: ComposerInput {
        #if canImport(AppKit)
            ComposerInput(
                String(localized: "Write to Claude…", bundle: #bundle), text: $model.text, isFocused: focus,
                regainsFocus: isActiveChat && takesFocus && regainsFocus, onKey: key,
                onPaste: { model.paste($0, undoManager: undoManager) },
                images: .attaching(to: model.attachments)
            )
        #else
            ComposerInput(
                String(localized: "Write to Claude…", bundle: #bundle), text: $model.text, isFocused: focus,
                onKey: key,
                onPaste: { model.paste($0, undoManager: undoManager) })
        #endif
    }

    /// isFocused says the text holds the focus, as the text tells it.
    private var isFocused: Bool {
        get { textFocus.isFocused }
        nonmutating set { textFocus.isFocused = newValue }
    }

    /// focus is whether the text holds the focus, as the text tells it, asked for in the active chat
    /// alone.
    private var focus: Binding<Bool> {
        textFocus.binding(asking: isActiveChat)
    }

    /// Takes a key of the text before it does: Return sends, Escape closes, stops, or goes back to the
    /// tasks the chat was opened from, ↑ and ↓ move in an open list, ⇧Tab switches the mode.
    private func key(_ key: ComposerKey) -> Bool {
        let model = model
        navigation?.stayInChat()
        switch key {
        case .submit: Task { await model.submit() }
        case .escape:
            Task { if await !model.escape(), !model.canSend { navigation?.returnToTasks(from: model.sessionID) } }
        case .upArrow: return model.moveSelection(by: -1)
        case .downArrow: return model.moveSelection(by: 1)
        case .backtab: Task { await model.cycleMode() }
        }
        return true
    }

    /// A binding that shows the value of the session and sends a command when the menu picks
    /// another: the chip changes once the service says so.
    private func selection(_ value: String, send: @escaping @MainActor (String) async -> Void) -> Binding<String> {
        Binding(get: { value }, set: { picked in Task { await send(picked) } })
    }

    private func actions(for prompt: PermissionPrompt) -> [DockAction] {
        func answer(_ answer: PromptAnswer) -> () -> Void {
            { Task { await model.answer(prompt, with: answer) } }
        }
        switch prompt.kind {
        case .tool:
            return [
                DockAction(
                    id: "allow", title: String(localized: "Allow", bundle: #bundle), isPrimary: true, key: .return,
                    action: answer(.allow)),
                DockAction(id: "always", title: String(localized: "Always", bundle: #bundle), action: answer(.always)),
                DockAction(
                    id: "refuse", title: String(localized: "Deny", bundle: #bundle), key: .escape,
                    action: answer(.refuse)),
            ]
        case .plan:
            return [
                DockAction(
                    id: "allow", title: String(localized: "Run", bundle: #bundle), isPrimary: true, key: .return,
                    action: answer(.allow)),
                DockAction(id: "revise", title: String(localized: "Edit", bundle: #bundle), action: answer(.revise)),
                DockAction(
                    id: "refuse", title: String(localized: "Deny", bundle: #bundle), key: .escape,
                    action: answer(.refuse)),
            ]
        case .questions:
            return [
                DockAction(
                    id: "answer", title: String(localized: "Answer", bundle: #bundle),
                    isPrimary: model.canAnswer(prompt), key: .return,
                    action: answer(.allow)),
                DockAction(
                    id: "refuse", title: String(localized: "Deny", bundle: #bundle), key: .escape,
                    action: answer(.refuse)),
            ]
        }
    }
}

/// ComposerGlass names the shapes of glass of the composer: the pill of each line it pins above its
/// bubble, and the bubble, or the dock that takes its place.
enum ComposerGlass: Hashable {
    case connection
    case activity
    case failure
    case bubble

    /// shown tells which pills show, the value their coming and going animates on: the activity
    /// changing its phase or its tool moves no glass.
    static func shown(connection: ConnectionReading?, activity: ActivityReading?, failure: SendFailure?) -> [Bool] {
        [connection != nil, activity != nil, failure != nil]
    }
}

/// DockKeys reads the keys of the answers of a dock.
@MainActor enum DockKeys {
    /// validation is the answer Return gives: the primary one, nil while no answer is primary, as
    /// for a question not answered yet.
    static func validation(in actions: [DockAction]) -> (@MainActor () -> Void)? {
        guard let primary = actions.first(where: { $0.boundKey == .return }) else { return nil }
        return { primary.action() }
    }
}

#Preview("Light") {
    ComposerPreview().previewEnvironment(.light)
}

#Preview("Dark") {
    ComposerPreview().previewEnvironment(.dark)
}

private struct ComposerPreview: View {
    var body: some View {
        VStack(spacing: Spacing.l) {
            ComposerScreen(sessionID: "working", store: Self.store(state: .working))
            ComposerScreen(sessionID: "waiting", store: Self.store(state: .waiting, permission: true))
        }
        .padding(Spacing.l)
        .frame(width: Size.composer)
    }

    /// A store holding one session of the given state, asking to run a command when told.
    static func store(state: Hubloo_V1_SessionState, permission: Bool = false) -> Store {
        let id = state == .working ? "working" : "waiting"
        var session = PreviewFixtures.session(id, "Auth in a middleware", cwd: "/repo", state: state)
        session.settings.model = "claude-opus-5-5"
        session.settings.effort = "high"
        session.settings.permissionMode = "auto"
        if permission {
            var request = Hubloo_V1_PermissionRequest()
            request.requestID = "req_1"
            request.toolName = "Bash"
            request.inputJson = #"{"command":"npm run test:e2e"}"#
            session.pendingPermissions = [request]
        }
        return Store(snapshot: StoreSnapshot(machines: [PreviewFixtures.machineID: .init(sessions: [session])]))
    }
}
