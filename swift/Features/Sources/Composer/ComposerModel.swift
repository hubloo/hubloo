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
            lookup?.cancel()
            lookup = Task { await refreshSuggestions() }
        }
    }
    /// The entries of the open "/" or "@" list, empty when closed.
    public private(set) var suggestions: [Suggestion] = []
    /// The highlighted entry, which Return picks.
    public private(set) var selectedSuggestionID: Suggestion.ID?
    /// Whether the composer is back, over a plan, to say what to change in it.
    public private(set) var isRevisingPlan = false
    /// What the user chose and wrote in the question dock, for the request it answers. It is kept
    /// until another request comes, so an answer that does not go through loses nothing.
    private var draft = QuestionDraft()
    /// The request whose last answer did not go through, for the dock to show it.
    public private(set) var failedRequestID: String?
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
    @ObservationIgnored private var trigger: SuggestionTrigger?
    /// The search of the entries of the list for the text being written; the next keystroke
    /// cancels it.
    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored private var escapes = EscapeTracker()
    @ObservationIgnored private let logger = Logger(subsystem: "com.hubloo.app", category: "composer")

    /// The composer of the session sessionID, its waiting messages in the outbox of the app. The
    /// commands, the model catalog and the suggestions default to those of the Store.
    public init(
        sessionID: String, store: Store, outbox: ComposerOutbox, commands: (any SessionCommands)? = nil,
        catalog: (any ModelCatalog)? = nil, suggestions: (any SuggestionSource)? = nil
    ) {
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

    /// What the activity line shows, while the agent works.
    public var activity: ActivityReading? {
        guard isBusy, let activity = store.liveState(for: sessionID).activity else { return nil }
        return ActivityReading(activity)
    }

    /// Whether the text holds something to send.
    public var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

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
    /// The permission mode of the session.
    public var mode: Kit.PermissionMode { SessionSettingsMenus.mode(session?.settings.permissionMode ?? "") }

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
        await selectMode(SessionSettingsMenus.mode(after: mode.rawValue).rawValue)
    }

    // MARK: - Sending

    /// Return: picks the highlighted suggestion, or sends the text. While the agent works, the
    /// message waits in the outbox; over a plan being revised, it is what to change.
    public func submit() async {
        if let selected = suggestions.first(where: { $0.id == selectedSuggestionID }) {
            accept(selected)
            return
        }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        text = ""
        if isRevisingPlan, let request = session?.pendingPermissions.first {
            isRevisingPlan = false
            await update {
                try await $0.sendPlanBack(self.sessionID, requestID: request.requestID, feedback: message)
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
                text = message
                logger.error("send a message: \(error.localizedDescription, privacy: .public)")
            }
        }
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

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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

    /// Updates the list for the text being written: closed without a token, else the entries the
    /// source finds for it. The list shown stays until they come, and a search that a later
    /// keystroke overtook changes nothing.
    public func refreshSuggestions() async {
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

    // MARK: - Answers

    /// The options chosen in the question dock of prompt.
    public func choices(for prompt: PermissionPrompt) -> [Int: Set<Int>] {
        draft.requestID == prompt.requestID ? draft.choices : [:]
    }

    /// The texts written in the question dock of prompt.
    public func texts(for prompt: PermissionPrompt) -> [Int: String] {
        draft.requestID == prompt.requestID ? draft.texts : [:]
    }

    /// Keeps the options chosen in the question dock of prompt.
    public func setChoices(_ choices: [Int: Set<Int>], for prompt: PermissionPrompt) {
        draft = QuestionDraft(requestID: prompt.requestID, choices: choices, texts: texts(for: prompt))
    }

    /// Keeps the texts written in the question dock of prompt.
    public func setTexts(_ texts: [Int: String], for prompt: PermissionPrompt) {
        draft = QuestionDraft(requestID: prompt.requestID, choices: choices(for: prompt), texts: texts)
    }

    /// Whether every question of prompt has an answer, so the dock may send them.
    public func canAnswer(_ prompt: PermissionPrompt) -> Bool {
        guard case .questions(let questions) = prompt.kind else { return true }
        return QuestionAnswers.isComplete(questions, choices: choices(for: prompt), texts: texts(for: prompt))
    }

    /// Answers the prompt of the dock: the questions with what the user chose and wrote.
    public func answer(_ prompt: PermissionPrompt, with answer: PromptAnswer) async {
        switch answer {
        case .allow:
            if case .questions(let questions) = prompt.kind {
                guard canAnswer(prompt) else { return }
                let answers = QuestionAnswers.answers(
                    to: questions, choices: choices(for: prompt), texts: texts(for: prompt))
                await send(for: prompt.requestID) {
                    try await $0.answerQuestions(self.sessionID, requestID: prompt.requestID, answers: answers)
                }
            } else {
                await self.answer(requestID: prompt.requestID, allow: true)
            }
        case .always: await self.answer(requestID: prompt.requestID, allow: true, always: true)
        case .refuse: await self.answer(requestID: prompt.requestID, allow: false)
        case .revise: isRevisingPlan = true
        }
    }

    /// Whether the last answer to prompt did not go through.
    public func isFailed(_ prompt: PermissionPrompt) -> Bool {
        failedRequestID == prompt.requestID
    }

    private func answer(requestID: String, allow: Bool, always: Bool = false) async {
        await send(for: requestID) {
            try await $0.answerPermission(
                self.sessionID, requestID: requestID, allow: allow, always: always, message: "")
        }
    }

    /// Sends an answer to the request requestID, and keeps whether it went through.
    private func send(for requestID: String, _ command: @MainActor (any SessionCommands) async throws -> Void) async {
        failedRequestID = await update(command) ? nil : requestID
    }

    @discardableResult
    private func update(_ command: @MainActor (any SessionCommands) async throws -> Void) async -> Bool {
        do {
            try await command(commands)
            return true
        } catch {
            logger.error("send a command: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

/// QuestionDraft is what the user chose and wrote in the question dock of one request.
private struct QuestionDraft {
    var requestID = ""
    var choices: [Int: Set<Int>] = [:]
    var texts: [Int: String] = [:]
}
