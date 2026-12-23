import DesignSystem
import FeatureCore
import Foundation
import Kit
import Observation
import os

/// PromptAnswer is an answer of the dock that replaces the composer.
public enum PromptAnswer: Sendable, Equatable {
    /// Autoriser, or Lancer for a plan.
    case allow
    /// Toujours: allow the tool from now on.
    case always
    /// Refuser.
    case refuse
    /// Modifier: the composer comes back to say what to change in the plan.
    case revise
}

/// ComposerModel drives the composer of a session: the text, the "/" and "@" lists, sending, the
/// messages waiting in the queue of the agent, the model picker and the mode chip, the keys, and the
/// answers to the agent. It reads the Store and sends commands; it never writes the state of the
/// session.
@MainActor @Observable
public final class ComposerModel {
    public let sessionID: String
    /// The text being written; changing it updates the suggestion lists.
    public var text = "" {
        didSet {
            guard text != oldValue else { return }
            if sendFailed && !canSend { sendFailed = false }
            startLookup()
            keepDraft()
        }
    }
    /// The long texts pasted, shown as pills and sent after the text, in the order they came.
    public internal(set) var pastes: [PastedSnippet] = [] {
        didSet { keepDraft() }
    }
    /// The images attached to the message, shown as chips and sent with it.
    public let attachments = ImageAttachments()
    /// The number of the next paste.
    @ObservationIgnored var nextPasteID = 0
    /// The entries of the open "/" or "@" list, empty when closed.
    public internal(set) var suggestions: [Suggestion] = []
    /// The highlighted entry, which Return picks.
    public internal(set) var selectedSuggestionID: Suggestion.ID?
    /// Whether the composer is back, over a plan, to say what to change in it.
    public internal(set) var isRevisingPlan = false
    /// What the user chose and wrote in the question dock, for the request it answers. It is kept
    /// until another request comes, so an answer that does not go through loses nothing.
    var draft = QuestionDraft()
    /// The request whose last answer did not go through, for the dock to show it.
    public private(set) var failedRequestID: String?
    /// Why the last message did not go through: its text and its images are back in the composer,
    /// which says so until it is sent again or cleared.
    public internal(set) var sendFailure: SendFailure?
    /// The last message that did not go through, its images, and the identifier it went under.
    @ObservationIgnored var unsent: UnsentMessage?

    /// A new identifier of a message.
    static func newMessageID() -> String { UUID().uuidString.lowercased() }
    /// Whether the last message did not go through.
    public internal(set) var sendFailed: Bool {
        get { sendFailure != nil }
        set { sendFailure = newValue ? sendFailure ?? .notSent : nil }
    }
    /// What a double press of Escape does: the chat starts its rewind.
    @ObservationIgnored public var onRewind: (@MainActor () -> Void)?
    /// The waiting cards the chat shows, which a message answers; none for a composer without a chat.
    @ObservationIgnored public var waitingCardIDs: @MainActor () -> [String] = { [] }
    /// What a message relaunching an imported session needs from the app; without it, the message
    /// goes alone.
    @ObservationIgnored public var relaunch: Relaunch?

    @ObservationIgnored let store: Store
    @ObservationIgnored let commands: any SessionCommands
    @ObservationIgnored let catalog: any ModelCatalog
    /// What keeps the text, the pastes and the images not sent while the chat is off screen; nil
    /// keeps nothing.
    @ObservationIgnored let drafts: ComposerDrafts?
    /// What reads the messages waiting in the queue out of the items, again only where they changed.
    @ObservationIgnored let queue = QueueReader()
    @ObservationIgnored let suggestionSource: any SuggestionSource
    /// The settings of the app, read as they change; nil leaves every setting to its default.
    @ObservationIgnored let settings: SettingsModel?
    @ObservationIgnored var trigger: SuggestionTrigger?
    /// The search of the entries of the list for the text being written; the next keystroke
    /// cancels it.
    @ObservationIgnored var lookup: Task<Void, Never>?
    @ObservationIgnored private var escapes = EscapeTracker()
    @ObservationIgnored private let logger = Logger(subsystem: "com.hubloo.app", category: "composer")

    /// The composer of the session sessionID. The commands, the model catalog and the suggestions
    /// default to those of the Store; settings are those of the app. drafts give it back what it
    /// held and had not sent as its chat showed last, and keep what it holds from then on.
    public init(
        sessionID: String, store: Store, commands: (any SessionCommands)? = nil,
        catalog: (any ModelCatalog)? = nil, suggestions: (any SuggestionSource)? = nil,
        settings: SettingsModel? = nil, drafts: ComposerDrafts? = nil
    ) {
        self.settings = settings
        self.drafts = drafts
        self.sessionID = sessionID
        self.store = store
        self.commands = commands ?? store
        let catalog = catalog ?? StoreModelCatalog(store: store)
        self.catalog = catalog
        suggestionSource = suggestions ?? SessionSuggestionSource(store: store)
        models = catalog.keptModels(for: sessionID) ?? []
        defaults = catalog.keptDefaults(for: sessionID)
        runningEffort = catalog.keptRunningEffort(for: sessionID)
        if let draft = drafts?.draft(of: sessionID) { bringBack(draft) }
        attachments.onChange = { [weak self] in self?.keepDraft() }
    }

    // MARK: - What the composer shows

    var session: Hubloo_V1_Session? { store.session(sessionID) }

    /// Whether the agent works: a message then waits in its queue until it takes it.
    public var isBusy: Bool { session.map { SessionActivity.isBusy($0.state) } ?? false }

    /// The oldest question the agent waits an answer for, which replaces the composer; the next one
    /// follows once it is answered.
    public var prompt: PermissionPrompt? {
        guard let session, let request = session.pendingPermissions.first, !isRevisingPlan else { return nil }
        return PermissionPrompt(request, of: session.taskID, in: store.tasks)
    }

    /// Whether the settings of the app show the activity line.
    public var showsActivityLine: Bool { settings?.settings.appearance.showActivityLine ?? true }

    /// What the activity line shows, while the agent works and the settings show it, but for the
    /// line of a lost connection: it would count on from what the machine said last. An agent that
    /// starts without a word of the user has nothing else on the screen to say that it does: its line
    /// runs before it tells what it is doing.
    public var activity: ActivityReading? {
        guard showsActivityLine, isBusy, connection == nil else { return nil }
        if let activity = store.activity(for: sessionID) { return ActivityReading(activity) }
        guard let session, session.taskStart != .unspecified else { return nil }
        return ActivityReading(startingSince: session.updateTime.date)
    }

    /// Whether the text, a paste or an image holds something to send.
    public var canSend: Bool { !pastes.isEmpty || attachments.holdsAny || !Self.isBlank(text) }

    /// Whether the round button stops the agent rather than sends.
    public var showsStop: Bool { isBusy && !canSend }

    /// Whether Escape stops the agent: it works, and no list nor revision of a plan takes the key
    /// first.
    public var stopsOnEscape: Bool { isBusy && suggestions.isEmpty && !isRevisingPlan }

    // MARK: - Settings

    /// The model the session names, empty when it leaves it to the settings of its machine.
    public var model: String { session?.settings.model ?? "" }
    /// The effort the session names, empty when it leaves it to its machine.
    public var effort: String { session?.settings.effort ?? "" }
    /// The effort the agent of the session runs with, as last known, when the session names none.
    public private(set) var runningEffort: String?
    /// Whether the defaults of the machine are those it told last, rather than the last known
    /// standing in while it tells none.
    public private(set) var defaultsAreCurrent = true
    /// The model and the effort the machine runs a session that names none with, as last known.
    public private(set) var defaults: ModelDefaults?
    /// What the model picker of the session shows, and what its choices name: the model and the
    /// effort the session names, else those its machine runs it with.
    public var selection: ModelSelection {
        ModelSelection(
            setting: ModelSetting(model: model, effort: effort), models: models, defaults: defaults,
            defaultsAreCurrent: defaultsAreCurrent, runningEffort: runningEffort,
            reportedWindow: store.contextWindow(of: sessionID))
    }
    /// The permission mode the agent of the session runs in, or will once its next message starts it.
    public var mode: Kit.PermissionMode {
        SessionSettingsMenus.mode(session?.settings.permissionMode ?? "", default: modeWithoutSetting)
    }

    /// The mode a session that names none runs in. A message relaunching an imported session gives
    /// it the mode of the settings of the app; any other starts the agent in its own default.
    private var modeWithoutSetting: Kit.PermissionMode {
        guard let session, relaunch != nil, SessionPresentation.needsRelaunchSettings(session) else {
            return .default
        }
        return settings?.settings.sessions.permissionMode ?? AppSettings().sessions.permissionMode
    }

    /// The models of the model menu: the last known for the session or its folder, then those
    /// loadModels gets.
    public private(set) var models: [ModelChoice] = []

    /// Asks the catalog for the models of the menu when it opens; the models last known show
    /// meanwhile.
    public func loadModels(force: Bool = false) async {
        if let kept = catalog.keptModels(for: sessionID) { models = kept }
        models = force ? await catalog.reloadModels(for: sessionID) : await catalog.models(for: sessionID)
        defaults = catalog.keptDefaults(for: sessionID) ?? defaults
        runningEffort = catalog.keptRunningEffort(for: sessionID) ?? runningEffort
        defaultsAreCurrent = catalog.defaultsAreCurrent(for: sessionID)
    }

    /// Asks the machine, when the session names no model or no effort, which ones it runs: the
    /// picker then shows them rather than a default whose value is unknown. A machine that does not
    /// tell yet, such as one whose menu kept is too old to, is asked again a few times, the last
    /// known shown meanwhile.
    public func loadDefaultsIfNeeded(attempts: Int = 4, pause: Duration = .seconds(Store.menuRetryDelay)) async {
        guard model.isEmpty || effort.isEmpty else { return }
        for attempt in 0..<attempts {
            if attempt > 0 {
                let shown = selection
                let settled =
                    shown.shownModel != nil && shown.shownEffort != nil && catalog.defaultsAreCurrent(for: sessionID)
                guard !settled, (try? await Task.sleep(for: pause)) != nil else { return }
            }
            await loadModels()
        }
    }

    /// Applies a choice of the model picker: the model and the effort it changes are sent together,
    /// and the picker shows them once the service says so.
    public func choose(_ choice: ModelPickerChoice) async {
        let next = selection.applying(choice)
        let model = next.model == self.model ? nil : next.model
        let effort = next.effort == self.effort ? nil : next.effort
        guard model != nil || effort != nil else { return }
        let sent = await update {
            try await $0.updateSession(self.sessionID, title: nil, model: model, effort: effort, permissionMode: nil)
        }
        // The agent that switches model runs the effort of the model it switches to: the one it ran
        // goes, and the machine is asked the new one now rather than once its menu is old.
        if sent, model != nil, next.effort.isEmpty {
            runningEffort = nil
            await loadModels(force: true)
        }
    }

    /// Switches the permission mode of the session.
    public func selectMode(_ mode: String) async {
        await update {
            try await $0.updateSession(self.sessionID, title: nil, model: nil, effort: nil, permissionMode: mode)
        }
    }

    /// ⇧Tab: switches to the next mode.
    public func cycleMode() async {
        await selectMode(SessionSettingsMenus.mode(after: mode).rawValue)
    }

    // MARK: - Sending

    /// Return: picks the highlighted suggestion, or sends the text and the images, once those
    /// being prepared are ready. While the agent works, the message reaches it at once and waits in
    /// its queue until the agent takes it, in between two steps of its turn; over a plan being
    /// revised, the text is what to change, and the images wait in the composer. A message without
    /// images answers the cards the chat shows waiting as the user presses Return, in their words,
    /// rather than going to the agent.
    public func submit() async {
        if let selected = suggestions.first(where: { $0.id == selectedSuggestionID }) {
            accept(selected)
            return
        }
        // Read before any await: a card that comes meanwhile was never seen, and goes unanswered.
        let answering = waitingCardIDs()
        await imagesPrepared()
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pasted = pastes
        let message = Self.message(typed: typed, pastes: pasted)
        let revising = isRevisingPlan ? session?.pendingPermissions.first : nil
        let attached = revising == nil ? images : []
        guard !message.isEmpty || !attached.isEmpty else { return }
        sendFailed = false
        text = ""
        pastes = []
        attachments.remove(attached)
        if let request = revising {
            isRevisingPlan = false
            let sent = await update {
                try await $0.sendPlanBack(self.sessionID, requestID: request.requestID, feedback: message)
            }
            if !sent {
                // The plan waits still: the composer stays over it, with what was written.
                isRevisingPlan = true
                giveBack(typed: typed, pasted: pasted)
            }
        } else {
            // The message given back after a failure goes again under its identifier, which the
            // service takes once; another text or other images make another message.
            let imageIDs = attached.map(\.image.id)
            let isSameMessage = unsent.map { $0.text == message && $0.imageIDs == imageIDs } ?? false
            let id = isSameMessage ? unsent?.clientMessageID ?? Self.newMessageID() : Self.newMessageID()
            unsent = nil
            do {
                let snapshot = try await relaunchSnapshot()
                try await commands.sendMessage(
                    sessionID, text: message, images: attached.map(\.image), snapshot: snapshot, clientMessageID: id,
                    answersCardIDs: answering)
                if snapshot != nil { relaunch?.relaunched(sessionID) }
            } catch {
                unsent = UnsentMessage(text: message, imageIDs: imageIDs, clientMessageID: id)
                giveBack(typed: typed, pasted: pasted, images: attached, failure: SendFailure(error))
                logger.error("send a message: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Puts back in the composer a message that did not go through, and says why. What the user
    /// typed, pasted or attached while it was on its way stays, after it.
    private func giveBack(
        typed: String, pasted: [PastedSnippet], images attached: [AttachedImage] = [],
        failure: SendFailure = .notSent
    ) {
        pastes = pasted + pastes
        attachments.restore(attached)
        text = Self.draft(joining: [typed, text])
        sendFailure = failure
    }

    /// Sends again the message that did not go through, as it is in the composer: a list the
    /// text opened is closed rather than picked from.
    public func retrySend() async {
        lookup?.cancel()
        dismissSuggestions()
        await submit()
    }

    /// relaunchSnapshot is the snapshot of the settings a message to an imported session carries,
    /// for its machine, nil for any other session.
    private func relaunchSnapshot() async throws -> PreparedSnapshot? {
        guard let session, SessionPresentation.needsRelaunchSettings(session), let relaunch else { return nil }
        return try await relaunch.settings(store.machine(of: sessionID) ?? session.machineID)
    }

    /// The round button: stops the agent, or sends.
    public func pressRoundButton() async {
        if showsStop { await stop() } else { await submit() }
    }

    /// Stops the agent; the messages waiting in its queue come next, all together, in the order they
    /// were sent. The stop names those shown: a turn one of them opened since goes on.
    public func stop() async {
        await update { try await $0.interrupt(self.sessionID, queued: self.queuedMessages.map(\.clientMessageID)) }
    }

    /// Puts a text and the previews of its images back in the composer, to edit and send again: the
    /// chips of the previews say they go at reduced size.
    public func edit(_ text: String, images: [PastedImage] = []) {
        self.text = text
        attachments.attach(images, asPreviews: true)
    }

    /// Whether text holds only spaces and line breaks; it stops at the first other character, so a
    /// long text costs nothing on each key.
    static func isBlank(_ text: String) -> Bool {
        !text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    // MARK: - Keys

    /// Escape: closes a list or the revision of a plan, stops the agent; twice, starts the rewind.
    /// It returns whether the press did something.
    @discardableResult
    public func escape(at instant: ContinuousClock.Instant = .now) async -> Bool {
        if escapes.press(at: instant) == .double, let onRewind {
            onRewind()
            return true
        }
        if !suggestions.isEmpty {
            dismissSuggestions()
            escapes.reset()
        } else if isRevisingPlan {
            isRevisingPlan = false
            escapes.reset()
        } else if stopsOnEscape {
            await stop()
        } else {
            return false
        }
        return true
    }

    /// Sends an answer to the request requestID, and keeps whether it went through.
    func send(for requestID: String, _ command: @MainActor (any SessionCommands) async throws -> Void) async {
        failedRequestID = await update(command) ? nil : requestID
    }

    @discardableResult
    func update(_ command: @MainActor (any SessionCommands) async throws -> Void) async -> Bool {
        do {
            try await command(commands)
            return true
        } catch {
            logger.error("send a command: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
