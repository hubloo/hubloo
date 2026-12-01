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

/// ComposerModel drives the composer of a session: the text, the "/" and "@" lists, sending or
/// queueing, the settings chips, the keys, and the answers to the agent. It reads the Store and
/// sends commands; it never writes the state of the session.
@MainActor @Observable
public final class ComposerModel {
    public let sessionID: String
    /// The text being written; changing it updates the suggestion lists.
    public var text = "" {
        didSet {
            guard text != oldValue else { return }
            if sendFailed && !canSend { sendFailed = false }
            startLookup()
        }
    }
    /// The long texts pasted, shown as pills and sent after the text, in the order they came.
    public internal(set) var pastes: [PastedSnippet] = []
    /// The number of the next paste.
    @ObservationIgnored var nextPasteID = 0
    /// The entries of the open "/" or "@" list, empty when closed.
    public private(set) var suggestions: [Suggestion] = []
    /// The highlighted entry, which Return picks.
    public private(set) var selectedSuggestionID: Suggestion.ID?
    /// Whether the composer is back, over a plan, to say what to change in it.
    public internal(set) var isRevisingPlan = false
    /// What the user chose and wrote in the question dock, for the request it answers. It is kept
    /// until another request comes, so an answer that does not go through loses nothing.
    var draft = QuestionDraft()
    /// The request whose last answer did not go through, for the dock to show it.
    public private(set) var failedRequestID: String?
    /// Whether the last message did not go through: its text is back in the composer, which says so
    /// until it is sent again or cleared.
    public internal(set) var sendFailed = false
    /// What a double press of Escape does: the chat starts its rewind.
    @ObservationIgnored public var onRewind: (@MainActor () -> Void)?
    /// What a message relaunching an imported session needs from the app; without it, the message
    /// goes alone.
    @ObservationIgnored public var relaunch: Relaunch?

    @ObservationIgnored let store: Store
    @ObservationIgnored let commands: any SessionCommands
    @ObservationIgnored public let outbox: ComposerOutbox
    @ObservationIgnored let catalog: any ModelCatalog
    @ObservationIgnored let suggestionSource: any SuggestionSource
    /// The settings of the app, read as they change; nil leaves every setting to its default.
    @ObservationIgnored let settings: SettingsModel?
    @ObservationIgnored private var trigger: SuggestionTrigger?
    /// The search of the entries of the list for the text being written; the next keystroke
    /// cancels it.
    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored private var escapes = EscapeTracker()
    @ObservationIgnored private let logger = Logger(subsystem: "com.hubloo.app", category: "composer")

    /// The composer of the session sessionID, its waiting messages in the outbox of the app. The
    /// commands, the model catalog and the suggestions default to those of the Store; settings are
    /// those of the app.
    public init(
        sessionID: String, store: Store, outbox: ComposerOutbox, commands: (any SessionCommands)? = nil,
        catalog: (any ModelCatalog)? = nil, suggestions: (any SuggestionSource)? = nil,
        settings: SettingsModel? = nil
    ) {
        self.settings = settings
        self.sessionID = sessionID
        self.store = store
        self.commands = commands ?? store
        self.outbox = outbox
        self.catalog = catalog ?? StoreModelCatalog(store: store)
        suggestionSource = suggestions ?? SessionSuggestionSource(store: store)
    }

    // MARK: - What the composer shows

    var session: Hubloo_V1_Session? { store.session(sessionID) }

    /// Whether the agent works: a message then waits in the outbox.
    public var isBusy: Bool { session.map { SessionActivity.isBusy($0.state) } ?? false }

    /// The oldest question the agent waits an answer for, which replaces the composer; the next one
    /// follows once it is answered.
    public var prompt: PermissionPrompt? {
        guard let request = session?.pendingPermissions.first, !isRevisingPlan else { return nil }
        return PermissionPrompt(request)
    }

    /// Whether the settings of the app show the activity line.
    public var showsActivityLine: Bool { settings?.settings.appearance.showActivityLine ?? true }

    /// What the activity line shows, while the agent works and the settings show it.
    public var activity: ActivityReading? {
        guard showsActivityLine, isBusy, let activity = store.liveState(for: sessionID).activity else { return nil }
        return ActivityReading(activity)
    }

    /// Whether the text, or a paste, holds something to send.
    public var canSend: Bool { !pastes.isEmpty || !Self.isBlank(text) }

    /// Whether the round button stops the agent rather than sends.
    public var showsStop: Bool { isBusy && !canSend }

    /// Whether Escape stops the agent: it works, and no list nor revision of a plan takes the key
    /// first.
    public var stopsOnEscape: Bool { isBusy && suggestions.isEmpty && !isRevisingPlan }

    /// The messages waiting for the turn to end.
    public var queuedMessages: [QueuedMessage] { outbox.messages(in: sessionID) }

    // MARK: - Settings

    /// The model of the session, empty for the default of its machine.
    public var model: String { session?.settings.model ?? "" }
    /// The effort of the session, empty for the default.
    public var effort: String { session?.settings.effort ?? "" }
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

    /// The models of the model menu, once loadModels asked for them.
    public private(set) var models: [ModelChoice] = []

    /// The efforts the model of the session takes, nil when unknown.
    public var efforts: [String]? { SessionSettingsMenus.efforts(of: model, in: models) }

    /// Asks the catalog for the models of the menu: when the menu opens, since the machine may start
    /// the agent to answer.
    public func loadModels() async {
        models = await catalog.models(for: sessionID)
    }

    /// Switches the model of the session.
    public func selectModel(_ model: String) async {
        await update {
            try await $0.updateSession(self.sessionID, title: nil, model: model, effort: nil, permissionMode: nil)
        }
    }

    /// Switches the effort of the session.
    public func selectEffort(_ effort: String) async {
        await update {
            try await $0.updateSession(self.sessionID, title: nil, model: nil, effort: effort, permissionMode: nil)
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

    /// Return: picks the highlighted suggestion, or sends the text. While the agent works, the
    /// message waits in the outbox; over a plan being revised, it is what to change.
    public func submit() async {
        if let selected = suggestions.first(where: { $0.id == selectedSuggestionID }) {
            accept(selected)
            return
        }
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pasted = pastes
        let message = Self.message(typed: typed, pastes: pasted)
        guard !message.isEmpty else { return }
        sendFailed = false
        text = ""
        pastes = []
        if isRevisingPlan, let request = session?.pendingPermissions.first {
            isRevisingPlan = false
            let sent = await update {
                try await $0.sendPlanBack(self.sessionID, requestID: request.requestID, feedback: message)
            }
            if !sent {
                // The plan waits still: the composer stays over it, with what was written.
                isRevisingPlan = true
                giveBack(typed: typed, pasted: pasted)
            }
        } else if isBusy {
            outbox.enqueue(message, in: sessionID)
            outbox.watch(sessionID, in: store, through: commands)
        } else {
            do {
                let snapshot = try await relaunchSnapshot()
                try await commands.sendMessage(sessionID, text: message, now: false, snapshot: snapshot)
                if snapshot != nil { relaunch?.relaunched(sessionID) }
            } catch {
                giveBack(typed: typed, pasted: pasted)
                logger.error("send a message: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Puts back in the composer a message that did not go through, and says so. What the user typed
    /// or pasted while it was on its way stays, after it.
    private func giveBack(typed: String, pasted: [PastedSnippet]) {
        pastes = pasted + pastes
        text = Self.draft(joining: [typed, text])
        sendFailed = true
    }

    /// Sends again the message that did not go through, as it is in the composer: a list the
    /// text opened is closed rather than picked from.
    public func retrySend() async {
        lookup?.cancel()
        dismissSuggestions()
        await submit()
    }

    /// relaunchSnapshot is the snapshot of the settings a message to an imported session carries,
    /// nil for any other session.
    private func relaunchSnapshot() async throws -> SessionSnapshot? {
        guard let session, SessionPresentation.needsRelaunchSettings(session), let relaunch else { return nil }
        return try await relaunch.settings()
    }

    /// The round button: stops the agent, or sends.
    public func pressRoundButton() async {
        if showsStop { await stop() } else { await submit() }
    }

    /// Stops the agent, then sends what waits in the outbox.
    public func stop() async {
        await update { try await $0.interrupt(self.sessionID) }
        await outbox.flush(sessionID, through: commands) { [store, sessionID] in store.session(sessionID)?.state }
    }

    /// Sends a waiting message now.
    public func sendNow(_ message: QueuedMessage) async {
        await outbox.sendNow(message.id, in: sessionID, through: commands)
    }

    /// Cancels a waiting message.
    public func cancel(_ message: QueuedMessage) {
        outbox.cancel(message.id, in: sessionID)
    }

    /// Puts a text back in the composer, to edit and send again.
    public func edit(_ text: String) {
        self.text = text
    }

    /// Adds messages that never reached the agent after the text of the composer, to send again or
    /// not: one message, as the user would have written them in a row.
    public func restore(_ messages: [String]) {
        guard messages.contains(where: { !Self.isBlank($0) }) else { return }
        text = Self.draft(joining: [text] + messages)
    }

    /// The text of a draft made of parts, the blank ones left out, each separated from the next by
    /// an empty line.
    static func draft(joining parts: [String]) -> String {
        parts.filter { !isBlank($0) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: "\n\n")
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

    /// ↑ and ↓ in an open list: moves the highlight, round the list. It returns whether a list was
    /// open.
    @discardableResult
    public func moveSelection(by offset: Int) -> Bool {
        guard !suggestions.isEmpty else { return false }
        let index = suggestions.firstIndex { $0.id == selectedSuggestionID } ?? 0
        let count = suggestions.count
        selectedSuggestionID = suggestions[((index + offset) % count + count) % count].id
        return true
    }

    /// Completes the token of the list with the given entry: a file by its whole path. A folder
    /// leaves the list open on what it holds.
    public func accept(_ suggestion: Suggestion) {
        guard let trigger else { return }
        let isFolder = trigger.kind == .file && suggestion.id.hasSuffix("/")
        let completion = trigger.kind == .file ? "@" + suggestion.id : suggestion.name
        dismissSuggestions()
        text = trigger.complete(text, with: completion, isOpen: isFolder)
    }

    /// Highlights the entry under the pointer, which Return then picks.
    public func highlight(_ suggestionID: Suggestion.ID) {
        selectedSuggestionID = suggestionID
    }

    /// Closes the list, and drops a search still running, so it never opens it again.
    private func dismissSuggestions() {
        lookup?.cancel()
        suggestions = []
        selectedSuggestionID = nil
    }

    /// Updates the list for the text being written, in place of the search a keystroke started:
    /// only one search of the text runs, and the list follows it.
    public func refreshSuggestions() async {
        await startLookup().value
    }

    /// Starts the search of the text being written, and cancels the one it overtakes.
    @discardableResult
    private func startLookup() -> Task<Void, Never> {
        lookup?.cancel()
        let task = Task { await self.search() }
        lookup = task
        return task
    }

    /// Searches the list for the text being written: closed without a token, else the entries the
    /// source finds for it. The list shown stays until they come. A search a later keystroke
    /// overtook before it started asks nothing, and one overtaken on its way changes nothing.
    private func search() async {
        guard !Task.isCancelled else { return }
        let detected = SuggestionTrigger.detect(in: text)
        trigger = detected
        guard let detected else {
            dismissSuggestions()
            return
        }
        let found = await suggestionSource.suggestions(for: detected, in: sessionID)
        guard !Task.isCancelled, trigger == detected else { return }
        suggestions = found
        if !suggestions.contains(where: { $0.id == selectedSuggestionID }) {
            selectedSuggestionID = suggestions.first?.id
        }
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
